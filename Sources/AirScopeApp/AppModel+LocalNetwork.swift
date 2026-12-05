import Foundation
import AppKit
import SwiftUI
import AirScopeKit

/// 非受管网络 / 公共（酒店）网页认证 Wi-Fi 的本机观测逻辑。
/// 从 AppModel 拆出，与 AppModel+Diagnostics.swift 同构。
extension AppModel {

    // MARK: 模式判定

    /// 根据用户偏好 + 本地系统状态决定是否应进入本机观测模式（零外部请求）。
    func shouldUseUnmanagedMode(snapshot: LocalNetworkSnapshot) -> UnmanagedReason? {
        switch modePreference {
        case .localOnly:
            return .userSelected
        case .managed:
            return nil
        case .auto:
            // 1. 系统已识别出网页认证门户（DHCP Option 114 / CaptiveNetwork WaitingOnUI）
            if snapshot.captiveHint?.indicatesPortalNetwork == true || snapshot.captiveAPIURL != nil {
                return .captivePortalDetected
            }
            // 2. 当前所连子网与用户配置的受管路由器网段不同（如家里 192.168.1.1 vs 酒店 192.168.148.0/19）
            let host = currentHost
            if snapshot.matchesConfiguredRouterHost(host) == .differentSubnet {
                return .differentNetwork(gateway: snapshot.gatewayIP ?? "未知网关", configuredHost: host)
            }
            // 3. 若此前已经因路由器不可达降级为本机观测，保持降级直到网络发生变化（由 NWPathMonitor 重置）
            if case .unmanaged(.routerUnreachable) = monitoringMode {
                return .routerUnreachable
            }
            return nil
        }
    }

    // MARK: 单轮本机观测

    func enterAndTickUnmanaged(reason: UnmanagedReason,
                               snapshot: LocalNetworkSnapshot,
                               epoch: Int) async {
        let now = Date()
        let modeChanged = (monitoringMode != .unmanaged(reason))
        if modeChanged {
            monitoringMode = .unmanaged(reason)
            updateLatencyProbe()
            if lastLoggedUnmanagedReason != reason {
                lastLoggedUnmanagedReason = reason
                await pushEvent(.networkChanged, name: reason.title)
            }
        }

        // 采样本机主网卡 64 位收发计数器 → 实时速率 + 本会话累计
        if let iface = snapshot.primaryInterface,
           let counters = InterfaceTrafficSampler.readCounters(for: iface) {
            let sample = localTrafficCalc.ingest(counters, at: now)
            localTraffic = sample
            localHistory.append(.init(at: now,
                                      downBps: Double(sample.downBps),
                                      upBps: Double(sample.upBps)))
        }
        lastSync = now

        // 外网与网页认证探测：首次立刻测，之后每 30 秒复查一次（若用户开启了外网探测）
        if enableCaptiveProbe {
            let interval: TimeInterval = effectiveCaptiveState.needsLogin ? 12 : 30
            if now.timeIntervalSince(lastInternetProbeAt) >= interval {
                await performInternetProbe(captiveAPIURL: snapshot.captiveAPIURL)
            }
        } else if internetProbe.state != .unknown {
            internetProbe = InternetProbeResult(state: .unknown, checkedAt: now)
        }
    }

    /// 立即执行一次外网与网页认证检测（供"重新检测"按钮与后台周期共用）。
    func recheckInternetNow() {
        Task {
            if let sim = simulateHotelMode {
                isProbingInternet = true
                try? await Task.sleep(for: .milliseconds(350))
                let now = Date()
                internetProbe = simulatedProbeResult(for: sim, at: now)
                isProbingInternet = false
                return
            }
            let snap = HostEnvironment.capture()
            localNetwork = snap
            await performInternetProbe(captiveAPIURL: snap.captiveAPIURL)
        }
    }

    private func performInternetProbe(captiveAPIURL: URL?) async {
        guard !isProbingInternet else { return }
        isProbingInternet = true
        lastInternetProbeAt = Date()
        let result = await InternetProbe.probe(captiveAPIURL: captiveAPIURL)
        internetProbe = result
        isProbingInternet = false

        let effective = effectiveCaptiveState
        if let prev = lastEffectiveCaptiveState, prev != effective {
            switch effective {
            case .captiveRequired(_, let reason):
                await pushEvent(.captiveRequired, name: reason)
            case .online:
                await pushEvent(.internetUp, name: "当前网络已可访问外网")
            case .offline(let reason):
                await pushEvent(.internetDown, name: reason)
            case .unknown:
                break
            }
        }
        lastEffectiveCaptiveState = effective
    }

    // MARK: 派生状态与用户动作

    /// 综合外网探测结果与 macOS 系统 `CaptiveNetwork` 线索，给出最终认证状态。
    var effectiveCaptiveState: CaptivePortalState {
        if internetProbe.state != .unknown {
            return internetProbe.state
        }
        if let hint = localNetwork?.captiveHint {
            if hint.waitingOnUI {
                return .captiveRequired(portalURL: nil, reason: "系统检测到此网络需要网页登录")
            }
            if let stage = hint.stage?.lowercased() {
                if stage == "online" { return .online }
                if stage == "evaluate" || stage == "probe" {
                    return .captiveRequired(portalURL: nil, reason: "系统正在评估网页认证状态（可点击下方按钮检测或打开登录页）")
                }
            }
        }
        return .unknown
    }

    /// 解析当前最合适的酒店/公共 Wi-Fi 登录页地址。
    var resolvedPortalURL: URL {
        InternetProbe.resolvePortalURL(
            probeState: effectiveCaptiveState,
            apiInfo: internetProbe.apiInfo
        )
    }

    /// 在默认浏览器中打开认证门户页面。
    func openCaptivePortal() {
        NSWorkspace.shared.open(resolvedPortalURL)
    }

    /// 强制用明文 `captive.apple.com` 触发酒店认证页（门户自带链接打不开时的兜底）。
    func openAppleCaptiveTrigger() {
        NSWorkspace.shared.open(InternetProbe.appleCaptiveURL)
    }

    /// 统一状态文案（侧栏品牌头与菜单栏状态行共用）。
    var statusSummaryLabel: String {
        if isUnmanagedMode {
            guard localNetwork?.isConnectedToLAN == true else { return "未接入网络" }
            if effectiveCaptiveState.needsLogin { return "需网页认证" }
            if effectiveCaptiveState.isOnline { return "本机观测 · 在线" }
            if case .offline = effectiveCaptiveState { return "外网受限" }
            return "本机观测"
        }
        return connectionState.label
    }

    /// 统一状态色（侧栏圆点与菜单栏圆点共用）。
    var statusSummaryTint: Color {
        if isUnmanagedMode {
            guard localNetwork?.isConnectedToLAN == true else { return .red }
            if effectiveCaptiveState.needsLogin { return Theme.warn }
            if case .offline = effectiveCaptiveState { return Theme.warn }
            return effectiveCaptiveState.isOnline ? Theme.online : Theme.down
        }
        if connectionState.isLive { return Theme.online }
        if case .failed = connectionState { return .red }
        return Theme.warn
    }

    // MARK: 开发验收模式（-simulateHotel 1 / -simulateHotelOnline 1）

    func runSimulatedHotelLoop(mode: SimulatedHotelMode, epoch: Int) async {
        let needsPortal = (mode == .captiveRequired)
        monitoringMode = .unmanaged(.captivePortalDetected)
        updateLatencyProbe()
        let demoSnap = LocalNetworkSnapshot.simulatedHotelDemo(needsPortal: needsPortal)
        localNetwork = demoSnap
        internetProbe = simulatedProbeResult(for: mode, at: Date())
        await pushEvent(.networkChanged, name: "公共 / 认证 Wi-Fi（非受管）")
        if needsPortal {
            await pushEvent(.captiveRequired, name: "网关重定向至酒店认证门户")
        } else {
            await pushEvent(.internetUp, name: "认证已通过，外网可用")
        }

        var totalDown: Int64 = 18_400_000
        var totalUp: Int64 = 3_200_000
        while !Task.isCancelled {
            let now = Date()
            let down: Int64 = needsPortal
                ? Int64.random(in: 800...6_500)
                : Int64.random(in: 420_000...3_800_000)
            let up: Int64 = needsPortal
                ? Int64.random(in: 400...2_500)
                : Int64.random(in: 65_000...480_000)
            totalDown += down * Int64(max(1, Int(pollInterval)))
            totalUp += up * Int64(max(1, Int(pollInterval)))
            localTraffic = LocalTrafficSample(
                at: now,
                interfaceName: "en0",
                downBps: down,
                upBps: up,
                sessionDownBytes: totalDown,
                sessionUpBytes: totalUp,
                sessionErrors: 0
            )
            localHistory.append(.init(at: now, downBps: Double(down), upBps: Double(up)))
            lastSync = now
            try? await Task.sleep(for: .seconds(pollInterval))
        }
    }

    private func simulatedProbeResult(for mode: SimulatedHotelMode, at now: Date) -> InternetProbeResult {
        switch mode {
        case .captiveRequired:
            return InternetProbeResult(
                state: .captiveRequired(
                    portalURL: URL(string: "https://portal.hotel-demo.local/login"),
                    reason: "请求被重定向至认证门户（HTTP 302）"
                ),
                latencyMs: nil,
                checkedAt: now,
                apiInfo: CaptiveAPIResponse(
                    captive: true,
                    userPortalURL: URL(string: "https://portal.hotel-demo.local/login"),
                    venueInfoURL: URL(string: "https://hotel-demo.local/welcome"),
                    secondsRemaining: nil
                )
            )
        case .online:
            return InternetProbeResult(
                state: .online,
                latencyMs: 38.4,
                checkedAt: now,
                apiInfo: CaptiveAPIResponse(
                    captive: false,
                    userPortalURL: URL(string: "https://portal.hotel-demo.local/status"),
                    venueInfoURL: URL(string: "https://hotel-demo.local/welcome"),
                    secondsRemaining: 21_600
                )
            )
        }
    }
}

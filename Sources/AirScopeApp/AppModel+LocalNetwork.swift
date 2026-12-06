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
            // 1. 系统已明确观测到网页认证门户（CaptiveNetwork WaitingOnUI / DHCP 下发门户 API）。
            //    只认强信号：Stage 停在 Evaluate 不算——家庭网络也会如此。
            if snapshot.captiveHint?.indicatesPortalNetwork == true || snapshot.captiveAPIURL != nil {
                return .captivePortalDetected
            }
            // 2. 当前所连子网与用户配置的受管路由器网段不同（如家里 192.168.1.1 vs 酒店 192.168.148.0/19）
            let host = currentHost
            if snapshot.matchesConfiguredRouterHost(host) == .differentSubnet {
                return .differentNetwork(gateway: snapshot.gatewayIP ?? "未知网关", configuredHost: host)
            }
            // 3. 受管路由器连不上（或配置有误）达到降级条件：切到本机观测，但后台仍按退避
            //    节奏继续探测，恢复即自动切回——不再"一旦降级就粘住直到网络变化"。
            if routerRetry.shouldFallBack, let issue = routerRetry.issue {
                // 自己的外网探测已确认要网页登录（如酒店网关恰巧也是 192.168.1.1）：
                // 这是门户网络，该给"打开认证页"，而不是让人去核对路由器地址
                if internetProbe.state.needsLogin { return .captivePortalDetected }
                return .routerUnavailable(issue)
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
            if let stage = hint.stage?.lowercased(), stage == "online" { return .online }
            // Evaluate / Probe 没有结论：家庭网络也会长期停在这里，不能据此报"需网页认证"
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
            // 路由器没连上时不能只报"在线"：外网通 ≠ 受管监控正常
            if case .routerUnavailable = monitoringMode.unmanagedReason { return "本机观测 · 路由器未连接" }
            if effectiveCaptiveState.isOnline { return "本机观测 · 在线" }
            if case .offline = effectiveCaptiveState { return "外网受限" }
            return "本机观测"
        }
        return connectionState.label
    }

    /// 侧栏用的短状态。侧栏可以拖得很窄，放不下完整句子；
    /// 完整原因与修复入口在概览卡片和菜单栏弹窗里。
    var statusSummaryShortLabel: String {
        if isUnmanagedMode {
            guard localNetwork?.isConnectedToLAN == true else { return "未接入网络" }
            if effectiveCaptiveState.needsLogin { return "需网页认证" }
            if case .offline = effectiveCaptiveState { return "外网受限" }
            if case .routerUnavailable = monitoringMode.unmanagedReason { return "路由器未连接" }
            return "本机观测"
        }
        return switch connectionState {
        case .connected: "已连接"
        case .connecting: "连接中…"
        case .reconnecting: "重连中…"
        case .failed, .disconnected: "未连接路由器"
        }
    }

    /// 统一状态色（侧栏圆点与菜单栏圆点共用）。
    var statusSummaryTint: Color {
        if isUnmanagedMode {
            guard localNetwork?.isConnectedToLAN == true else { return .red }
            if effectiveCaptiveState.needsLogin { return Theme.warn }
            if case .offline = effectiveCaptiveState { return Theme.warn }
            if case .routerUnavailable = monitoringMode.unmanagedReason { return Theme.warn }
            return effectiveCaptiveState.isOnline ? Theme.online : Theme.down
        }
        if connectionState.isLive { return Theme.online }
        if case .failed = connectionState { return .red }
        return Theme.warn
    }

    /// 非受管模式下若是因为"路由器没连上"而降级（如密码没设置），返回其归因；
    /// 设备 / 流量 / Wi-Fi 页据此说真实原因，不套用"酒店/公共 Wi-Fi"的说法。
    var routerUnavailableIssue: ConnectionIssue? {
        if case .routerUnavailable(let issue)? = monitoringMode.unmanagedReason { return issue }
        return nil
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

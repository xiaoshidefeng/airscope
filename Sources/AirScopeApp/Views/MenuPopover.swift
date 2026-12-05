import SwiftUI
import AppKit
import Charts
import AirScopeKit

/// 菜单栏弹出面板（参考 stats/eul/NetworkMonitor 的信息密度与排版）：
/// - 受管模式：品牌 + 状态头部 → hero WAN 速率 → 迷你趋势 → 活跃设备（下钻）→ 底部主入口
/// - 非受管模式（酒店/公共 Wi-Fi）：品牌 + 本机模式头 → 认证引导条（如需）→ 本机 hero 速率 → 迷你趋势 → 公共网络速览（信号/安全/IP/网关/租约）→ 底部主入口
struct MenuPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettingsAction

    /// LSUIElement 应用常驻后台：先激活 App 再开窗口，否则窗口会创建在
    /// 其他应用后面，看起来像"点了没反应"。
    private func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if let win = NSApp.windows.first(where: {
                ($0.identifier?.rawValue.contains("main") ?? false) || $0.title == "AirScope"
            }), !win.isVisible {
                win.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// 打开设置（macOS 14+ openSettings 环境动作 + activate 置前兜底）。
    private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        openSettingsAction()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            NSApp.activate(ignoringOtherApps: true)
            if let win = NSApp.windows.first(where: {
                $0.title == "设置"
                    || $0.identifier?.rawValue.lowercased().contains("settings") == true
            }) {
                win.makeKeyAndOrderFront(nil)
            }
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            statusRow

            if model.isUnmanagedMode {
                unmanagedBannerIfNeeded
            } else if let issue = managedIssueBanner {
                managedIssueView(issue)
            }

            heroSpeeds

            // 迷你趋势图（受管=WAN 下行；非受管=本机网卡下行）
            if model.activeHistoryPoints.count > 2 {
                SpeedChart(points: Array(model.activeHistoryPoints.suffix(100)),
                           showsUp: false, showsAxes: false)
                    .frame(height: 44)
            }

            Divider()

            if model.isUnmanagedMode {
                unmanagedSummarySection
            } else {
                deviceSection
            }

            Divider()

            openMainRow
        }
        .padding(12)
        .frame(width: 320)
        // 关键：MenuBarExtra 的菜单材质在深色菜单栏下会显得过暗且与前景解析不一致，
        // 铺一层跟随系统外观的不透明底色保证文字对比度。
        .background(Color(nsColor: .windowBackgroundColor))
        .task { model.start() }
    }

    // MARK: 头部与状态行

    private var header: some View {
        HStack(spacing: 8) {
            BrandMark(size: 24)
            Text("AirScope")
                .font(.callout.weight(.semibold))
            if model.isUnmanagedMode {
                Chip(text: "本机观测")
            }
            Spacer()
            Button(action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("设置")

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("退出 AirScope")
        }
    }

    private var statusRow: some View {
        HStack(spacing: 6) {
            StatusDot(color: model.statusSummaryTint)
            if model.isUnmanagedMode {
                Text(unmanagedPrimaryHeadline)
                    .font(.caption)
                    .lineLimit(1)
            } else {
                Text(model.routerInfo?.model ?? model.connectionState.label)
                    .font(.caption)
                    .lineLimit(1)
                if model.routerInfo != nil {
                    Text("· \(model.connectionState.label)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if let sync = model.lastSync {
                Text(sync.formatted(.dateTime.hour().minute().second()))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
        .foregroundStyle(.primary)
    }

    private var unmanagedPrimaryHeadline: String {
        let state = model.effectiveCaptiveState.label
        if let wifi = model.localNetwork?.wifi {
            let band = wifi.band?.rawValue ?? "Wi-Fi"
            return "\(state) · \(band) \(wifi.rssi) dBm"
        }
        if let iface = model.localNetwork?.primaryInterface {
            return "\(state) · \(iface)"
        }
        return "未接入网络"
    }

    // MARK: 非受管模式认证/外网异常横幅

    @ViewBuilder
    private var unmanagedBannerIfNeeded: some View {
        let state = model.effectiveCaptiveState
        if case .captiveRequired(_, let reason) = state {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.open.trianglebadge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(Theme.warn)
                    Text("需要网页认证后才能上网")
                        .font(.caption.weight(.semibold))
                    Spacer()
                }
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if model.localNetwork?.proxyVPN.hasActiveTunnelOrProxy == true {
                    Text("检测到本地代理/VPN 开启，若登录页打不开请先临时关闭。")
                        .font(.caption2)
                        .foregroundStyle(Theme.warn)
                }
                HStack(spacing: 6) {
                    Button {
                        model.openCaptivePortal()
                    } label: {
                        Label("打开认证页", systemImage: "safari")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)

                    Button {
                        model.recheckInternetNow()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .controlSize(.small)
                    .disabled(model.isProbingInternet)
                    .help("重新检测认证状态")
                }
            }
            .padding(10)
            .background(Theme.warn.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if case .offline(let reason) = state {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(Theme.warn)
                    Text("外网不可达")
                        .font(.caption.weight(.semibold))
                    Spacer()
                }
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Button {
                        model.openAppleCaptiveTrigger()
                    } label: {
                        Label("唤起认证页", systemImage: "safari")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)

                    Button {
                        model.recheckInternetNow()
                    } label: {
                        Label("重测", systemImage: "arrow.clockwise")
                            .font(.caption)
                    }
                    .controlSize(.small)
                    .disabled(model.isProbingInternet)
                }
            }
            .padding(10)
            .background(Theme.warn.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    // MARK: 受管模式连接异常横幅

    private var managedIssueBanner: (reason: String, detail: String?)? {
        guard !model.connectionState.isLive, !model.useMock else { return nil }
        switch model.connectionState {
        case .failed(let msg):
            return (msg, nil)
        case .reconnecting(let n):
            return ("正在重连（第 \(n) 次尝试）", model.lastPollError)
        default:
            return model.lastPollError.map { ($0, nil) }
        }
    }

    private func managedIssueView(_ issue: (reason: String, detail: String?)) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.warn)
                Text(issue.reason)
                    .font(.caption)
                    .lineLimit(2)
                Spacer()
            }
            if let detail = issue.detail, detail != issue.reason {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Button {
                openSettings()
            } label: {
                Label("检查路由器设置", systemImage: "gearshape")
                    .font(.caption.weight(.medium))
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
        }
        .padding(10)
        .background(Theme.warn.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: Hero 速率

    private var heroSpeeds: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.isUnmanagedMode {
                let iface = model.localNetwork?.primaryInterface ?? "本机"
                SectionHeader(title: "本机实时速率 (\(iface))",
                              detail: model.localTraffic.map { "↓\(Fmt.bytes($0.sessionDownBytes))" })
            }
            HStack(alignment: .top) {
                HeroSpeed(direction: .down, bps: model.activeDownBps)
                Spacer()
                HeroSpeed(direction: .up, bps: model.activeUpBps)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
        }
    }

    // MARK: 非受管模式速览区（替代"活跃设备"）

    private var unmanagedSummarySection: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionHeader(title: "当前网络速览",
                          detail: model.localNetwork?.isLikelyPublicNetwork == true ? "公共/酒店 Wi-Fi" : "非受管局域网")

            if let snap = model.localNetwork, snap.isConnectedToLAN {
                VStack(spacing: 6) {
                    if let wifi = snap.wifi {
                        HStack(spacing: 6) {
                            SignalBarsView(bars: wifi.signalBars)
                            Text("\(wifi.signalQualityLabel)（\(wifi.rssi) dBm）")
                                .font(.caption)
                            Spacer()
                            Text("\(Int(wifi.txRateMbps.rounded())) Mbps")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    // 关键安全标签一目了然
                    HStack(spacing: 5) {
                        if let wifi = snap.wifi {
                            popoverPill(
                                text: wifi.security.isInsecure ? "开放无加密" : wifi.security.rawValue,
                                icon: wifi.security.isInsecure ? "lock.open.fill" : "lock.fill",
                                tint: wifi.security.isInsecure ? .red : Theme.online
                            )
                        }
                        if let rnd = snap.isMACRandomized {
                            popoverPill(
                                text: rnd ? "随机 MAC" : "硬件 MAC",
                                icon: rnd ? "checkmark.shield" : "exclamationmark.shield",
                                tint: rnd ? Theme.online : Theme.warn
                            )
                        }
                        if snap.proxyVPN.hasActiveTunnelOrProxy {
                            popoverPill(
                                text: snap.proxyVPN.hasVPN ? "VPN" : "代理已开",
                                icon: "network.badge.shield.half.filled",
                                tint: Theme.down
                            )
                        }
                        Spacer(minLength: 0)
                    }

                    // 本机 IP / 网关 + 租约剩余
                    HStack(spacing: 8) {
                        if let ip = snap.localIPv4 {
                            Text("本机 \(ip)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let gw = snap.gatewayIP {
                            Text("网关 \(gw)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }

                    if let remaining = model.internetProbe.apiInfo?.secondsRemaining {
                        HStack {
                            Text("认证剩余时长")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(Fmt.remaining(TimeInterval(remaining)))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(remaining < 1800 ? Theme.warn : .secondary)
                        }
                    } else if let leaseRem = snap.dhcp?.remainingSeconds() {
                        HStack {
                            Text("DHCP 租约剩余")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(Fmt.remaining(leaseRem))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(leaseRem < 600 ? Theme.warn : .secondary)
                        }
                    }
                }

                // 常用快捷操作（非待认证态也方便随时重新打开认证/续期页或复查外网）
                if !model.effectiveCaptiveState.needsLogin {
                    HStack(spacing: 6) {
                        if snap.captiveAPIURL != nil || snap.isLikelyPublicNetwork {
                            Button {
                                model.openCaptivePortal()
                            } label: {
                                Label("认证/门户页", systemImage: "safari")
                                    .font(.caption2)
                                    .frame(maxWidth: .infinity)
                            }
                            .controlSize(.small)
                        }
                        Button {
                            model.recheckInternetNow()
                        } label: {
                            Label(model.isProbingInternet ? "检测中…" : "检测外网", systemImage: "arrow.clockwise")
                                .font(.caption2)
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                        .disabled(model.isProbingInternet)
                    }
                    .padding(.top, 2)
                }
            } else {
                Text("当前未连接到任何 Wi-Fi 或有线网络")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            }
        }
    }

    private func popoverPill(text: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
            Text(text)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.13), in: Capsule())
        .foregroundStyle(tint)
    }

    // MARK: 受管模式活跃设备区

    private var deviceSection: some View {
        VStack(spacing: 6) {
            SectionHeader(title: "活跃设备",
                          detail: "\(model.onlineCount) 在线 · \(model.offlineCount) 离线")
            if model.topTrafficDevices.isEmpty {
                Text(model.connectionState.isLive ? "正在等待扫描…" : "未连接路由器")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 10)
            } else {
                VStack(spacing: 1) {
                    ForEach(model.topTrafficDevices) { record in
                        DevicePopoverRow(record: record) {
                            model.openDevice(record.id)
                            openMainWindow()
                        }
                    }
                }
            }
        }
    }

    /// 底部全宽主入口（NetworkMonitor PopoverOpenRow 模式）。
    private var openMainRow: some View {
        Button(action: openMainWindow) {
            HStack {
                Image(systemName: "arrow.up.forward.app")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("打开 AirScope")
                    .font(.callout.weight(.medium))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 弹窗设备行：图标块 + 名称 + 实时下行（总上下行已在 hero 区完整呈现，
/// 行内只保留主指标避免挤压名称），点击下钻设备详情。
struct DevicePopoverRow: View {
    let record: DeviceRegistry.Record
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                DeviceIconBlock(record: record, size: 26)
                Text(record.displayName)
                    .font(.callout)
                    .lineLimit(1)
                Spacer()
                Text("↓\(Fmt.bps(record.device.downloadSpeed))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.down.opacity(0.85))
                    .contentTransition(.numericText())
                    .animation(Theme.motion, value: Fmt.bps(record.device.downloadSpeed))
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(hovering ? Color.secondary : Color.secondary.opacity(0.3))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(hovering ? Color.primary.opacity(0.05) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

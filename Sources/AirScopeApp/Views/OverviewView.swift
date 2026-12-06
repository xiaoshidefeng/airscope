import SwiftUI
import Charts
import AppKit
import AirScopeKit

/// 概览页：
/// - 受管模式：网络状态 hero + 设备/实时 WAN 流量 + 趋势 + 活跃设备 + 最近事件
/// - 非受管模式（酒店/公共 Wi-Fi）：认证与模式 hero（含一键打开认证页 + 代理冲突提示）
///   + Wi-Fi 链路/本机实时流量 + 本机趋势 + 安全体检/连接租约详情 + 最近事件
struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettingsAction

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gap) {
                if model.isUnmanagedMode {
                    unmanagedHeroCard
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: Theme.gap) {
                            localWifiSummaryCard
                            localTrafficCard
                        }
                        VStack(spacing: Theme.gap) {
                            localWifiSummaryCard
                            localTrafficCard
                        }
                    }
                    Card(title: localTrendTitle, icon: "chart.xyaxis.line") {
                        SpeedChart(points: model.localHistory.all)
                            .frame(height: 160)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: Theme.gap) {
                            securityCheckCard
                            connectionDetailsCard
                        }
                        VStack(spacing: Theme.gap) {
                            securityCheckCard
                            connectionDetailsCard
                        }
                    }
                    recentEventsCard
                } else {
                    connectionCard
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: Theme.gap) {
                            devicesCard
                            trafficCard
                        }
                        VStack(spacing: Theme.gap) {
                            devicesCard
                            trafficCard
                        }
                    }
                    Card(title: trendTitle, icon: "chart.xyaxis.line") {
                        wanChart
                            .frame(height: 160)
                    }
                    activeDevicesCard
                    recentEventsCard
                }
            }
            .padding(Theme.pagePadding)
        }
        .navigationTitle("概览")
    }

    // MARK: - 非受管 / 公共（酒店）Wi-Fi 概览区块

    private var unmanagedHeroCard: some View {
        let state = model.effectiveCaptiveState
        let snap = model.localNetwork
        let reason = model.monitoringMode.unmanagedReason
        // 原因是"路由器没连上"（如密码没设置）时，头部必须点明，不能只报"外网已通"
        let routerIssue: ConnectionIssue? = if case .routerUnavailable(let issue)? = reason { issue } else { nil }
        let connected = snap?.isConnectedToLAN == true
        return Card(title: "当前网络（本机观测模式）", icon: "wifi") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    unmanagedStatusIconBlock(state: state, connected: connected,
                                             routerDisconnected: routerIssue != nil)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(unmanagedHeroTitle(state: state, connected: connected,
                                                    routerDisconnected: routerIssue != nil))
                                .font(.title3.weight(.semibold))
                            if let ms = model.internetProbe.latencyMs, state.isOnline {
                                Chip(text: String(format: "外网 %.0f ms", ms), systemImage: "globe")
                            }
                        }
                        if let reason {
                            Text(reason.explanation)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if case .captiveRequired(_, let detail) = state {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(Theme.warn)
                        } else if case .offline(let detail) = state {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(Theme.warn)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 5) {
                        if let ip = snap?.localIPv4 {
                            Chip(text: ip, systemImage: "laptopcomputer")
                        }
                        if let wifi = snap?.wifi {
                            Chip(text: wifi.specSummary, systemImage: "wifi")
                        } else if let iface = snap?.primaryInterface {
                            Chip(text: iface, systemImage: "network")
                        }
                        if let sync = model.lastSync {
                            Text("刷新于 \(sync.formatted(.dateTime.hour().minute().second()))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                // 酒店网页认证最常见踩坑提醒：本地代理/VPN 导致认证页弹不出或白屏
                if let snap, snap.proxyVPN.hasActiveTunnelOrProxy,
                   (state.needsLogin || !state.isOnline) {
                    HStack(spacing: 8) {
                        Image(systemName: "lightbulb.fill")
                            .font(.callout)
                            .foregroundStyle(Theme.warn)
                        Text("检测到 \(snap.proxyVPN.summaryLabel)。在酒店/公共 Wi-Fi 中，如果网页认证打不开或一直转圈，请先临时关闭代理或 VPN，完成登录后再重新开启。")
                            .font(.caption)
                            .foregroundStyle(.primary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warn.opacity(0.11),
                                in: RoundedRectangle(cornerRadius: Theme.cornerSmall, style: .continuous))
                }

                // 实用动作条：打开认证页 + 兜底触发页 + 重新检测 + 切回受管路由器
                HStack(spacing: 10) {
                    if state.needsLogin {
                        Button {
                            model.openCaptivePortal()
                        } label: {
                            Label("打开认证页面", systemImage: "safari")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button {
                            model.openAppleCaptiveTrigger()
                        } label: {
                            Label("用 captive.apple.com 触发", systemImage: "arrow.up.right.square")
                        }
                        .controlSize(.small)
                    } else if snap?.captiveAPIURL != nil || snap?.isLikelyPublicNetwork == true {
                        Button {
                            model.openCaptivePortal()
                        } label: {
                            Label("打开认证 / 门户页", systemImage: "safari")
                        }
                        .controlSize(.small)
                    }

                    Button {
                        model.recheckInternetNow()
                    } label: {
                        Label(model.isProbingInternet ? "检测中…" : "重新检测外网",
                              systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(model.isProbingInternet || !model.enableCaptiveProbe)

                    Spacer()

                    // 凭据问题的修复入口是主按钮：比"连回路由器"更可能一步解决
                    if let routerIssue, routerIssue.fix == .enterPassword {
                        Button {
                            openSettings()
                        } label: {
                            Label(routerIssue.actionTitle, systemImage: "key")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Button {
                        model.tryReconnectManagedRouter()
                    } label: {
                        Label("尝试连回受管路由器", systemImage: "wifi.router")
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .disabled(model.isConnectingToRouter)
                    .help("立即尝试连接已配置的路由器（当前配置：\(model.currentHost)）")
                }
            }
        }
    }

    private func openSettings() {
        openSettingsWindow(openSettingsAction)
    }

    private func unmanagedHeroTitle(state: CaptivePortalState, connected: Bool,
                                    routerDisconnected: Bool) -> String {
        guard connected else { return "本机未接入网络" }
        if routerDisconnected {
            switch state {
            case .online: return "路由器未连接 · 外网已通"
            case .offline: return "路由器未连接 · 外网暂不可达"
            case .captiveRequired, .unknown: return "路由器未连接 · 本机观测中"
            }
        }
        switch state {
        case .captiveRequired: return "需要网页认证后才能上网"
        case .online: return "外网已通 · 本机观测中"
        case .offline: return "已连入局域网 · 外网暂不可达"
        case .unknown: return "本机观测中（未开启外网探测）"
        }
    }

    @ViewBuilder
    private func unmanagedStatusIconBlock(state: CaptivePortalState, connected: Bool,
                                          routerDisconnected: Bool = false) -> some View {
        let tint: Color = {
            guard connected else { return .red }
            if state.needsLogin { return Theme.warn }
            if case .offline = state { return Theme.warn }
            if routerDisconnected { return Theme.warn }
            return state.isOnline ? Theme.online : Theme.down
        }()
        let symbol: String = {
            guard connected else { return "wifi.slash" }
            if state.needsLogin { return "lock.open.trianglebadge.exclamationmark" }
            if case .offline = state { return "wifi.exclamationmark" }
            if routerDisconnected { return "wifi.router" }
            return state.isOnline ? "globe" : "laptopcomputer"
        }()
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(tint.opacity(0.14))
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: 48, height: 48)
    }

    private var localWifiSummaryCard: some View {
        Card(title: "Wi-Fi 链路质量", icon: "wifi", trailing: { MoreLink(page: .wifi) }) {
            if let wifi = model.localNetwork?.wifi {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 18) {
                        HStack(spacing: 8) {
                            SignalBarsView(bars: wifi.signalBars)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(wifi.rssi) dBm")
                                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                Text("信号\(wifi.signalQualityLabel) · SNR \(wifi.snr) dB")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Divider().frame(height: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(Int(wifi.txRateMbps.rounded())) Mbps")
                                .font(.system(size: 20, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Text("无线协商速率")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    HStack(spacing: 6) {
                        Chip(text: wifi.security.rawValue,
                             systemImage: wifi.security.isInsecure ? "lock.open.fill" : "lock.fill")
                        if let band = wifi.band {
                            Chip(text: band.rawValue)
                        }
                        if let ch = wifi.channel, ch > 0 {
                            Chip(text: "信道 \(ch)")
                        }
                    }
                    if wifi.ssid == nil {
                        Text("未授予定位权限时 macOS 会隐藏 Wi-Fi 名称，无线信号与速率观测不受影响。")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.localNetwork?.isConnectedToLAN == true ? "当前使用有线或非 Wi-Fi 接口" : "未检测到活跃无线连接")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let iface = model.localNetwork?.primaryInterface {
                        Chip(text: "主接口 \(iface)", systemImage: "network")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var localTrafficCard: some View {
        let iface = model.localNetwork?.primaryInterface ?? "本机"
        return Card(title: "本机实时流量 (\(iface))", icon: "arrow.up.arrow.down",
                    trailing: { MoreLink(page: .traffic) }) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 26) {
                    HeroSpeed(direction: .down, bps: model.activeDownBps)
                    HeroSpeed(direction: .up, bps: model.activeUpBps)
                    Spacer()
                }
                if let sample = model.localTraffic {
                    Text("本会话累计 ↓\(Fmt.bytes(sample.sessionDownBytes)) · ↑\(Fmt.bytes(sample.sessionUpBytes))（仅本机网卡，非全网 WAN）")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                } else {
                    Text("读取本机 64 位网卡计数器中…")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var securityCheckCard: some View {
        Card(title: "公共网络安全体检", icon: "checkmark.shield",
             trailing: { MoreLink(page: .diagnostics, text: "完整诊断") }) {
            let checks = model.localNetwork?.securityChecks ?? []
            if checks.isEmpty {
                Text("暂无网络环境信息")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(checks) { check in
                        PublicCheckRow(check: check)
                    }
                }
            }
        }
    }

    private var connectionDetailsCard: some View {
        let snap = model.localNetwork
        return Card(title: "连接与租约信息", icon: "network") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text("本机 IP").foregroundStyle(.secondary)
                    if let ip = snap?.localIPv4 {
                        CopyableText(text: ip, monospaced: true)
                    } else {
                        Text("—")
                    }
                }
                GridRow {
                    Text("默认网关").foregroundStyle(.secondary)
                    if let gw = snap?.gatewayIP {
                        CopyableText(text: gw, monospaced: true)
                    } else {
                        Text("—")
                    }
                }
                if let mask = snap?.subnetMask {
                    GridRow {
                        Text("子网掩码").foregroundStyle(.secondary)
                        let suffix = snap?.prefixLength.map { " (/\($0))" } ?? ""
                        Text("\(mask)\(suffix)")
                            .font(.callout.monospacedDigit())
                    }
                }
                if let remaining = model.internetProbe.apiInfo?.secondsRemaining {
                    GridRow {
                        Text("认证有效期").foregroundStyle(.secondary)
                        Text("剩余约 \(Fmt.remaining(TimeInterval(remaining)))")
                            .foregroundStyle(remaining < 1800 ? Theme.warn : .primary)
                    }
                }
                if let dhcp = snap?.dhcp, let rem = dhcp.remainingSeconds() {
                    GridRow {
                        Text("DHCP 租约").foregroundStyle(.secondary)
                        let exp = dhcp.expirationTime?.formatted(.dateTime.hour().minute()) ?? ""
                        Text("剩余 \(Fmt.remaining(rem))（\(exp) 到期）")
                            .font(.callout.monospacedDigit())
                    }
                }
                if let portalHost = snap?.captiveAPIURL?.host {
                    GridRow {
                        Text("认证门户").foregroundStyle(.secondary)
                        Text(portalHost)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                    }
                }
                if let dns = snap?.dnsServers, !dns.isEmpty {
                    GridRow {
                        Text("DNS").foregroundStyle(.secondary)
                        Text(dns.prefix(2).joined(separator: ", "))
                            .font(.callout.monospaced())
                    }
                }
            }
            .font(.callout)
        }
    }

    private var localTrendTitle: String {
        let points = model.localHistory.all
        guard let first = points.first?.at else { return "本机速率趋势" }
        let minutes = Int(Date().timeIntervalSince(first) / 60)
        if minutes >= 1 { return "本机速率趋势（最近 \(minutes) 分钟）" }
        return "本机速率趋势（数据积累中，\(points.count) 个采样点）"
    }

    // MARK: - 受管路由器概览区块（原样保留）

    /// 网络状态 hero：状态图标块 + 连接描述 + WAN 元信息；连不上时内嵌归因与修复入口。
    private var connectionCard: some View {
        Card(title: "网络状态", icon: "gauge.with.needle") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    statusIconBlock
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.connectionState.label)
                            .font(.title3.weight(.semibold))
                        if let info = model.routerInfo {
                            Text("\(info.vendor) \(info.model ?? "") · \(info.firmwareVersion ?? "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        // 运行时长来自上一轮数据：断连后不再当作当前状态展示
                        if model.connectionState.isLive, let uptime = model.status.uptimeSeconds {
                            Text("路由器已运行 \(Duration.seconds(uptime).formatted(.units(width: .narrow)))")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        if let wanIP = model.status.wanIP, model.status.wanConnected, !model.isManagedDataStale {
                            Chip(text: wanIP, systemImage: "globe")
                        }
                        if let sync = model.lastRouterSync {
                            Text("\(model.isManagedDataStale ? "最后同步" : "同步于") \(Fmt.syncStamp(sync))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(model.isManagedDataStale ? AnyShapeStyle(Theme.warn) : AnyShapeStyle(.tertiary))
                        }
                    }
                }
                // 连不上时给出真实归因（密码没设置 / 不正确 / 连不上…）、已持续多久与修复入口；
                // 卡片标题已是 issue.title，横幅里不再重复
                if let issue = model.connectionIssue, !model.connectionState.isLive, !model.useMock {
                    RouterIssueView(issue: issue, showsTitle: false, onOpenSettings: openSettings,
                                    onUseLocalOnly: { model.setModePreference(.localOnly) })
                }
            }
        }
    }

    @ViewBuilder
    private var statusIconBlock: some View {
        let tint: Color = model.status.wanConnected && model.connectionState.isLive
            ? Theme.online : Theme.warn
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(tint.opacity(0.14))
            Image(systemName: model.connectionState.isLive ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: 48, height: 48)
    }

    private var devicesCard: some View {
        Card(title: "设备", icon: "laptopcomputer.and.iphone", trailing: { MoreLink(page: .devices) }) {
            // 受管数据过期时计数显示「—」：断连前的"5 在线"不是现在的状态
            HStack(alignment: .center, spacing: 22) {
                MiniStat(icon: "checkmark.circle.fill", tint: Theme.online,
                         value: model.isManagedDataStale ? nil : model.onlineCount, label: "在线")
                Divider().frame(height: 30)
                MiniStat(icon: "moon.circle.fill", tint: .secondary,
                         value: model.isManagedDataStale ? nil : model.offlineCount, label: "离线")
                Divider().frame(height: 30)
                MiniStat(icon: "person.crop.circle.badge.clock", tint: Theme.warn,
                         value: model.isManagedDataStale ? nil : guestCount, label: "访客")
                Spacer()
            }
        }
    }

    private var trafficCard: some View {
        Card(title: "实时流量 (WAN)", icon: "arrow.up.arrow.down", trailing: { MoreLink(page: .traffic) }) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 26) {
                    // 数据过期时为 nil → 显示「—」，不把断连前冻结的旧速率当实时值
                    HeroSpeed(direction: .down, bps: model.liveDownBps)
                    HeroSpeed(direction: .up, bps: model.liveUpBps)
                    Spacer()
                }
                if model.isManagedDataStale {
                    StaleDataNote(lastSync: model.lastRouterSync)
                }
                Text("累计计数器此路由器不支持，图表为运行期观测")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    /// 活跃设备：图标块 + 名称 + 占 WAN 比重条（相对列表内峰值）+ 速率。
    private var activeDevicesCard: some View {
        Card(title: "活跃设备", icon: "dot.radiowaves.left.and.right", trailing: { MoreLink(page: .devices) }) {
            if model.isManagedDataStale {
                StaleDataNote(lastSync: model.lastRouterSync)
            }
            if model.topTrafficDevices.isEmpty {
                Text(model.connectionState.isLive ? "正在等待扫描…" : "未连接路由器")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            } else {
                let peak = max(model.topTrafficDevices.compactMap(\.device.downloadSpeed).max() ?? 0, 1)
                VStack(spacing: 4) {
                    ForEach(model.topTrafficDevices) { record in
                        ClickableRow(mac: record.id) {
                            DeviceIconBlock(record: record, size: 28)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.displayName)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                ShareBar(fraction: Double(record.device.downloadSpeed ?? 0) / Double(peak),
                                         tint: Theme.down)
                                    .frame(width: 110)
                            }
                            Spacer()
                            SpeedPair(down: model.isManagedDataStale ? nil : record.device.downloadSpeed,
                                      up: model.isManagedDataStale ? nil : record.device.uploadSpeed)
                                .font(.caption.monospacedDigit())
                        }
                    }
                }
            }
        }
    }

    private var recentEventsCard: some View {
        Card(title: "最近事件", icon: "bell", trailing: { MoreLink(page: .alerts) }) {
            if model.events.isEmpty {
                Text("暂无事件")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 2) {
                    ForEach(model.events.prefix(5)) { event in
                        eventRow(event)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func eventRow(_ event: AppEvent) -> some View {
        if let mac = event.deviceMAC {
            ClickableRow(mac: mac) { EventRow(event: event) }
        } else {
            EventRow(event: event)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
        }
    }

    /// 迷你统计块：图标块 + 数字 + 标签（设备卡三联用）。value 为 nil 时显示「—」（数据过期）。
    private struct MiniStat: View {
        let icon: String
        let tint: Color
        let value: Int?
        let label: String

        var body: some View {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(0.14))
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(value.map(String.init) ?? "—")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(Theme.motion, value: value)
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var guestCount: Int {
        model.devices.filter { $0.device.isOnline && $0.device.connectionType == .wifiGuest }.count
    }

    /// 标题如实反映缓冲区内的数据跨度（重启后从零积累，不谎称 30 分钟）。
    private var trendTitle: String {
        let points = model.wanHistory.all
        guard let first = points.first?.at, let last = points.last?.at else { return "下行趋势" }
        // 跨度算到最后一个采样点为止：断连后缓冲区不再增长，不能随墙钟把 5 分钟说成"最近 6 天"
        let minutes = Int(last.timeIntervalSince(first) / 60)
        if minutes >= 1 { return "下行趋势（最近 \(minutes) 分钟）" }
        return "下行趋势（数据积累中，\(points.count) 个采样点）"
    }

    private var wanChart: some View {
        SpeedChart(points: model.wanHistory.all)
            .frame(height: 160)
    }
}

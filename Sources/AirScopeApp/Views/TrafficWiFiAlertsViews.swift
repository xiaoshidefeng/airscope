import SwiftUI
import Charts
import AirScopeKit

/// 流量页：
/// - 受管模式：WAN 实时速率 hero + 趋势 + 多设备排行（会话累计/实时速率双口径）
/// - 非受管模式（酒店/公共 Wi-Fi）：本机网卡实时速率 + 本会话累计/错误计数 + 本机趋势 + 排行不可用说明
struct TrafficView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettingsAction

    @State private var rankMode: RankMode = .session

    enum RankMode: String, CaseIterable, Identifiable {
        case session = "会话累计"
        case live = "实时速率"
        var id: String { rawValue }
    }

    private struct RankItem: Identifiable {
        let id: String
        let name: String
        let record: DeviceRegistry.Record
        let primary: Double
        let downText: String
        let upText: String
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gap) {
                if model.isUnmanagedMode {
                    localHeroCard
                    Card(title: localTrendTitle, icon: "chart.xyaxis.line") {
                        SpeedChart(points: model.localHistory.all)
                            .frame(height: 180)
                    }
                    unmanagedRankingNotice
                } else {
                    heroCard
                    Card(title: wanTrendTitle, icon: "chart.xyaxis.line") {
                        SpeedChart(points: model.wanHistory.all)
                            .frame(height: 180)
                    }
                    rankingCard
                    Text("此路由器固件不提供累计流量计数器，趋势与排行均为 AirScope 运行期间的观测值。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .padding(Theme.pagePadding)
        }
        .navigationTitle("流量")
    }

    // MARK: 非受管模式本机流量

    private var localHeroCard: some View {
        let iface = model.localNetwork?.primaryInterface ?? "本机"
        return Card(title: "本机实时速率 (\(iface))", icon: "arrow.up.arrow.down") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 24) {
                    HeroSpeed(direction: .down, bps: model.activeDownBps)
                    Divider().frame(height: 44)
                    HeroSpeed(direction: .up, bps: model.activeUpBps)
                    Spacer()
                }
                if let sample = model.localTraffic {
                    Divider()
                    HStack(spacing: 22) {
                        StatTile(value: Fmt.bytes(sample.sessionDownBytes), label: "会话下载", tint: Theme.down)
                        StatTile(value: Fmt.bytes(sample.sessionUpBytes), label: "会话上传", tint: Theme.up)
                        StatTile(value: "\(sample.sessionErrors)", label: "接口错误包",
                                 tint: sample.sessionErrors > 0 ? Theme.warn : .secondary)
                        Spacer()
                    }
                }
                Text("数据来自 macOS 内核 64 位网卡计数器，仅统计本机流量（非路由器全网 WAN 流量）。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var localTrendTitle: String {
        let minutes = max(1, Int(Date().timeIntervalSince(model.localHistory.all.first?.at ?? Date()) / 60))
        return "本机流量趋势（运行 \(minutes) 分钟以来）"
    }

    private var unmanagedRankingNotice: some View {
        // 路由器没连上（如密码没设置）时说真实原因，不套用"离开家庭网络"的说法
        let routerIssue = model.routerUnavailableIssue
        return Card(title: "多设备流量排行", icon: "chart.bar.fill") {
            HStack(spacing: 12) {
                Image(systemName: "info.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(routerIssue == nil
                         ? "非受管网络下无法统计其他设备的带宽占用"
                         : "路由器未连接，暂时无法统计其他设备的带宽占用")
                        .font(.callout.weight(.medium))
                    Text(routerIssue?.explanation
                         ?? "设备级带宽排行需要登录受管路由器后台获取；回到家庭路由器网络后将自动恢复。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let routerIssue, routerIssue.fix == .enterPassword {
                    Button {
                        openSettingsWindow(openSettingsAction)
                    } label: {
                        Label(routerIssue.actionTitle, systemImage: "key")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Button("尝试连回路由器") {
                    model.tryReconnectManagedRouter()
                }
                .controlSize(.small)
                .disabled(model.isConnectingToRouter)
            }
        }
    }

    // MARK: 受管模式流量（原样保留）

    /// 实时速率 hero：下行/上行并列大数字（与概览、菜单栏同一套排版）。
    private var heroCard: some View {
        Card(title: "WAN 实时速率", icon: "arrow.up.arrow.down") {
            VStack(alignment: .leading, spacing: 6) {
                // 数据过期时为 nil → 显示「—」，不把断连前冻结的旧速率当实时值
                HStack(alignment: .top, spacing: 24) {
                    HeroSpeed(direction: .down, bps: model.liveDownBps)
                    Divider()
                        .frame(height: 44)
                    HeroSpeed(direction: .up, bps: model.liveUpBps)
                    Spacer()
                }
                if model.isManagedDataStale {
                    StaleDataNote(lastSync: model.lastRouterSync)
                }
            }
        }
    }

    private var wanTrendTitle: String {
        let minutes = max(1, Int(Date().timeIntervalSince(model.wanHistory.all.first?.at ?? Date()) / 60))
        return "WAN 趋势（运行 \(minutes) 分钟以来）"
    }

    private var rankingCard: some View {
        Card(title: "设备排行", icon: "chart.bar.fill",
             trailing: {
                Picker("口径", selection: $rankMode) {
                    ForEach(RankMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)
             }) {
            rankingList
        }
    }

    private var ranking: [RankItem] {
        let items: [RankItem]
        switch rankMode {
        case .session:
            items = model.deviceTotals.compactMap { mac, total -> RankItem? in
                guard let record = model.devices.first(where: { $0.device.mac.raw == mac }) else { return nil }
                return RankItem(id: mac, name: record.displayName, record: record,
                                primary: Double(total.downloadBytes),
                                downText: Fmt.bytes(total.downloadBytes),
                                upText: Fmt.bytes(total.uploadBytes))
            }
        case .live:
            items = model.devices.filter { $0.device.isOnline }.map { record in
                RankItem(id: record.id, name: record.displayName, record: record,
                         primary: Double(record.device.downloadSpeed ?? 0),
                         downText: Fmt.bps(record.device.downloadSpeed),
                         upText: Fmt.bps(record.device.uploadSpeed))
            }
        }
        return Array(items.sorted { $0.primary > $1.primary }.prefix(8))
    }

    /// 排行即下钻入口：名次 + 图标块 + 名称 + 占比条 + 上下行数值。
    private var rankingList: some View {
        let items = ranking
        let peak = max(items.first?.primary ?? 0, 1)
        return Group {
            if items.isEmpty {
                Text("正在积累数据…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        rankRow(index: idx + 1, item: item, peak: peak)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rankRow(index: Int, item: RankItem, peak: Double) -> some View {
        ClickableRow(mac: item.id) {
            Text("\(index)")
                .font(.callout.monospacedDigit().weight(.semibold))
                .foregroundStyle(index <= 3 ? Theme.down : Color.secondary.opacity(0.5))
                .frame(width: 20)
            DeviceIconBlock(record: item.record, size: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.callout)
                    .lineLimit(1)
                ShareBar(fraction: item.primary / peak, tint: Theme.down)
                    .frame(width: 140)
            }
            Spacer()
            Text("↓\(item.downText) ↑\(item.upText)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// Wi-Fi 页：
/// - 受管模式：双频电台面板（每频段一块）+ 无线客户端（点击下钻）
/// - 非受管模式（酒店/公共 Wi-Fi）：本机无线链路实时质量（RSSI/底噪/SNR/协商速率/信道/协议/加密）
///   + 智能卡顿归因与安全建议 + 公共网络客户端不可见说明
struct WiFiView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gap) {
                if model.isUnmanagedMode {
                    localWiFiDetailCard
                    localWiFiGuidanceCard
                    unmanagedClientsCard
                } else {
                    radioCard
                    clientCard
                }
            }
            .padding(Theme.pagePadding)
        }
        .navigationTitle("Wi-Fi")
    }

    // MARK: 非受管模式 Wi-Fi 链路诊断

    private var localWiFiDetailCard: some View {
        Card(title: "本机无线链路（\(model.localNetwork?.wifi?.interfaceName ?? "Wi-Fi")）",
             icon: "wifi") {
            if let wifi = model.localNetwork?.wifi {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center, spacing: 24) {
                        HStack(spacing: 10) {
                            SignalBarsView(bars: wifi.signalBars)
                            StatTile(value: "\(wifi.rssi) dBm",
                                     label: "信号强度（\(wifi.signalQualityLabel)）",
                                     tint: wifi.signalBars >= 3 ? Theme.online : Theme.warn)
                        }
                        Divider().frame(height: 36)
                        StatTile(value: "\(wifi.snr) dB",
                                 label: "信噪比（底噪 \(wifi.noise) dBm）",
                                 tint: wifi.snr >= 25 ? Theme.online : Theme.warn)
                        Divider().frame(height: 36)
                        StatTile(value: "\(Int(wifi.txRateMbps.rounded())) Mbps",
                                 label: "物理协商速率",
                                 tint: Theme.down)
                        Spacer()
                    }

                    Divider()

                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                        GridRow {
                            Text("网络名称 (SSID)").foregroundStyle(.secondary)
                            Text(wifi.ssid ?? "系统已隐藏（未授予定位权限）")
                                .foregroundStyle(wifi.ssid == nil ? .secondary : .primary)
                        }
                        GridRow {
                            Text("频段与信道").foregroundStyle(.secondary)
                            Text(wifi.specSummary)
                        }
                        GridRow {
                            Text("加密方式").foregroundStyle(.secondary)
                            HStack(spacing: 5) {
                                Image(systemName: wifi.security.isInsecure ? "lock.open.fill" : "lock.fill")
                                    .foregroundStyle(wifi.security.isInsecure ? .red : Theme.online)
                                Text(wifi.security.rawValue)
                                    .foregroundStyle(wifi.security.isInsecure ? .red : .primary)
                            }
                        }
                        if let rnd = model.localNetwork?.isMACRandomized {
                            GridRow {
                                Text("私有 Wi-Fi 地址").foregroundStyle(.secondary)
                                Text(rnd ? "已启用随机 MAC" : "未启用（使用硬件 MAC）")
                                    .foregroundStyle(rnd ? Theme.online : Theme.warn)
                            }
                        }
                    }
                    .font(.callout)
                }
            } else {
                Text("当前未连接 Wi-Fi（可能正在使用有线网络或 Wi-Fi 已关闭）")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            }
        }
    }

    private var localWiFiGuidanceCard: some View {
        Card(title: "链路解读与实用建议", icon: "lightbulb") {
            let tips = buildWiFiGuidance()
            VStack(alignment: .leading, spacing: 10) {
                ForEach(tips, id: \.title) { tip in
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: tip.icon)
                            .font(.callout)
                            .foregroundStyle(tip.tint)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tip.title)
                                .font(.callout.weight(.medium))
                            Text(tip.body)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private struct GuidanceTip {
        let icon: String
        let tint: Color
        let title: String
        let body: String
    }

    private func buildWiFiGuidance() -> [GuidanceTip] {
        var tips: [GuidanceTip] = []
        if let wifi = model.localNetwork?.wifi {
            if wifi.rssi >= -67 && wifi.txRateMbps >= 100 {
                tips.append(GuidanceTip(
                    icon: "checkmark.circle.fill",
                    tint: Theme.online,
                    title: "无线链路本身畅通（协商速率 \(Int(wifi.txRateMbps.rounded())) Mbps）",
                    body: "如果网页打开慢或视频卡顿，瓶颈更可能在酒店上游出口带宽、限速策略或认证网关，而不是你房间到 AP 的无线信号。"
                ))
            } else if wifi.rssi < -75 {
                tips.append(GuidanceTip(
                    icon: "exclamationmark.triangle.fill",
                    tint: Theme.warn,
                    title: "无线信号偏弱（\(wifi.rssi) dBm）",
                    body: "房间内距走廊 AP 较远或穿墙衰减明显，容易导致重试和丢包；靠近门口或切换其他楼层信号源可能改善。"
                ))
            } else {
                tips.append(GuidanceTip(
                    icon: "wifi",
                    tint: Theme.down,
                    title: "无线信号中等（\(wifi.rssi) dBm · SNR \(wifi.snr) dB）",
                    body: "日常浏览和语音通常够用；若需稳定大文件传输，可关注诊断页的网关延迟抖动情况。"
                ))
            }

            if wifi.security.isInsecure {
                tips.append(GuidanceTip(
                    icon: "lock.open.fill",
                    tint: .red,
                    title: "当前为开放无加密 Wi-Fi",
                    body: "网页认证 Wi-Fi 普遍不启用无线层加密。请确保访问 HTTPS 网站，处理工作或敏感信息时建议开启 VPN。"
                ))
            }
        }

        if model.effectiveCaptiveState.needsLogin {
            let proxyNote = model.localNetwork?.proxyVPN.hasActiveTunnelOrProxy == true
                ? "当前检测到系统代理/VPN 开启，若浏览器打不开登录页，请先临时关闭它们。"
                : "可直接在概览或菜单栏点击「打开认证页面」完成网页登录。"
            tips.append(GuidanceTip(
                icon: "safari",
                tint: Theme.warn,
                title: "当前需要完成网页认证",
                body: proxyNote
            ))
        }

        if tips.isEmpty {
            tips.append(GuidanceTip(
                icon: "info.circle",
                tint: .secondary,
                title: "本机观测模式运行正常",
                body: "仅采集 macOS 本地无线指标与网卡统计，不访问路由器后台。"
            ))
        }
        return tips
    }

    private var unmanagedClientsCard: some View {
        Card(title: "同网无线客户端", icon: "iphone.radiowaves.left.and.right") {
            // 路由器没连上（如密码没设置）时说真实原因，不套用"公共网络"的说法
            Text(model.routerUnavailableIssue.map { "路由器未连接，无法读取无线客户端列表。\($0.fallbackNote)" }
                 ?? "当前为非受管公共网络，无法读取接入点（AP）上的其他房客/终端列表。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 受管模式 Wi-Fi（原样保留）

    private var radioCard: some View {
        Card(title: "无线电台", icon: "wifi.router") {
            if let wifi = model.status.wifi {
                VStack(spacing: 10) {
                    if let ssid = wifi.unifiedSSID?.nonEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("易展统一 SSID")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(ssid)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                        }
                    }
                    // 宽时两块并排，窄时堆叠（详情分栏拖窄不挤爆）
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: Theme.gap) {
                            ForEach(Array(wifi.radios.enumerated()), id: \.offset) { _, radio in
                                RadioPanel(radio: radio).frame(maxWidth: .infinity)
                            }
                        }
                        VStack(alignment: .leading, spacing: Theme.gap) {
                            ForEach(Array(wifi.radios.enumerated()), id: \.offset) { _, radio in
                                RadioPanel(radio: radio)
                            }
                        }
                    }
                }
            } else {
                Text("路由器未上报无线信息")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 单频段面板：图标块 + SSID + 信道元信息，右侧开关状态点。
    private struct RadioPanel: View {
        let radio: WiFiInfo.Radio

        private var tint: Color { radio.band == WiFiBand.band5G ? Theme.down : Theme.warn }
        private var channelText: String {
            radio.channel == nil || radio.channel == 0 ? "信道 auto" : "信道 \(radio.channel!)"
        }

        var body: some View {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tint.opacity(0.14))
                    Image(systemName: "wifi")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(radio.ssid ?? "—")
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text("\(radio.band.rawValue) · \(channelText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusDot(color: radio.enabled ? Theme.online : Theme.offline)
            }
            .padding(10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var clientCard: some View {
        Card(title: "无线客户端", icon: "iphone.radiowaves.left.and.right") {
            let wireless = model.devices.filter { $0.device.isOnline && $0.device.connectionType != .wired }
            if wireless.isEmpty {
                Text("暂无无线客户端在线")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 2) {
                    ForEach(wireless) { record in
                        ClickableRow(mac: record.id) {
                            DeviceIconBlock(record: record, size: 28)
                            Text(record.displayName)
                                .font(.callout)
                                .lineLimit(1)
                            if let band = record.device.wifiBand {
                                Chip(text: band.rawValue)
                            }
                            Spacer()
                            Text("↓\(Fmt.bps(record.device.downloadSpeed))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Theme.down.opacity(0.85))
                        }
                    }
                }
            }
        }
    }
}

/// 事件页：按天分组（今天/昨天/更早），设备类事件可点击 → 下钻到设备详情。
struct AlertsView: View {
    @Environment(AppModel.self) private var model

    private struct DayGroup: Identifiable {
        let id: String
        let label: String
        let events: [AppEvent]
    }

    var body: some View {
        List {
            ForEach(dayGroups) { group in
                Section(group.label) {
                    ForEach(group.events) { event in
                        Button {
                            if let mac = event.deviceMAC {
                                model.openDevice(mac)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                EventRow(event: event, showsDate: true)
                                Spacer()
                                if event.isDeviceEvent {
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!event.isDeviceEvent)
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .overlay {
            if model.events.isEmpty {
                ContentUnavailableView("暂无事件", systemImage: "bell",
                                       description: Text("设备上下线、WAN 状态、公共网络切换与网页认证变化都会记录在这里"))
            }
        }
        .navigationTitle("事件")
    }

    /// 内存事件（≤100 条）按自然日分组，保持原有时间倒序。
    private var dayGroups: [DayGroup] {
        let cal = Calendar.current
        var order: [String] = []
        var buckets: [String: [AppEvent]] = [:]
        for event in model.events {
            let key = String(cal.startOfDay(for: event.at).timeIntervalSince1970)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(event)
        }
        return order.compactMap { key in
            guard let events = buckets[key], let first = events.first else { return nil }
            let day = cal.startOfDay(for: first.at)
            let dateText = day.formatted(.dateTime.month().day())
            let label: String
            if cal.isDateInToday(day) { label = "今天 · \(dateText)" }
            else if cal.isDateInYesterday(day) { label = "昨天 · \(dateText)" }
            else { label = dateText }
            return DayGroup(id: key, label: label, events: events)
        }
    }
}

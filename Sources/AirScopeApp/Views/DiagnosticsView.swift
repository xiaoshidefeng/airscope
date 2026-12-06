import SwiftUI
import Charts
import AirScopeKit

/// 诊断页：
/// - 受管模式：自检清单 + WAN 可用性 + 每小时流量分布 + 频段分布 + 掉线统计 + 新面孔 + 管理口延迟探测
/// - 非受管模式（酒店/公共 Wi-Fi）：公共网络自检 + 当前网关延迟探测（直连不走代理）+ 网络参数/门户线索明细 + 安全体检
struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @State private var data = AppModel.DiagnosticsData()
    @State private var keychain: KeychainStore.ReadResult = .notFound

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gap) {
                if model.isUnmanagedMode {
                    unmanagedSelfCheckCard
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: Theme.gap) {
                            latencyCard
                            unmanagedNetworkParamsCard
                        }
                        VStack(spacing: Theme.gap) {
                            latencyCard
                            unmanagedNetworkParamsCard
                        }
                    }
                    unmanagedSecurityAuditCard
                } else {
                    selfCheckCard
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: Theme.gap) { wanCard; radioCard }
                        VStack(spacing: Theme.gap) { wanCard; radioCard }
                    }
                    hourlyCard
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: Theme.gap) { latencyCard; flappingCard }
                        VStack(spacing: Theme.gap) { latencyCard; flappingCard }
                    }
                    newDevicesCard
                }
            }
            .padding(Theme.pagePadding)
        }
        .navigationTitle("诊断")
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func refresh() async {
        data = await model.loadDiagnosticsData()
        keychain = KeychainStore.read()
    }

    // MARK: 自检模型

    private struct CheckItem: Identifiable {
        let name: String
        let detail: String
        let state: State
        enum State { case ok, warn, fail }

        var id: String { name }
        var icon: String {
            switch state {
            case .ok: "checkmark.circle.fill"
            case .warn: "exclamationmark.circle.fill"
            case .fail: "xmark.circle.fill"
            }
        }
        var tint: Color {
            switch state {
            case .ok: Theme.online
            case .warn: .orange
            case .fail: .red
            }
        }
    }

    // MARK: - 非受管模式诊断区块

    private var unmanagedCheckItems: [CheckItem] {
        var items: [CheckItem] = []
        let snap = model.localNetwork

        items.append(CheckItem(
            name: "监控模式",
            detail: model.monitoringMode.unmanagedReason?.title ?? "本机观测模式",
            state: .ok
        ))

        if let snap, snap.isConnectedToLAN {
            let cidr = snap.prefixLength.map { "/\($0)" } ?? ""
            items.append(CheckItem(
                name: "本机网络接口",
                detail: "\(snap.primaryInterface ?? "—") · \(snap.localIPv4 ?? "—")\(cidr) · 网关 \(snap.gatewayIP ?? "—")",
                state: .ok
            ))
        } else {
            items.append(CheckItem(name: "本机网络接口", detail: "未获取到局域网 IPv4 地址", state: .fail))
        }

        let captive = model.effectiveCaptiveState
        switch captive {
        case .online:
            let ms = model.internetProbe.latencyMs.map { String(format: " · %.0f ms", $0) } ?? ""
            items.append(CheckItem(name: "外网与网页认证", detail: "外网已通\(ms)", state: .ok))
        case .captiveRequired(_, let reason):
            items.append(CheckItem(name: "外网与网页认证", detail: "需要网页认证（\(reason)）", state: .warn))
        case .offline(let reason):
            items.append(CheckItem(name: "外网与网页认证", detail: "外网不可达（\(reason)）", state: .fail))
        case .unknown:
            items.append(CheckItem(
                name: "外网与网页认证",
                detail: model.enableCaptiveProbe ? "尚未完成首轮检测" : "已在设置中关闭外网探测",
                state: .warn
            ))
        }

        if let wifi = snap?.wifi {
            let st: CheckItem.State = wifi.signalBars >= 3 ? .ok : .warn
            items.append(CheckItem(
                name: "无线链路",
                detail: "\(wifi.rssi) dBm（\(wifi.signalQualityLabel)）· SNR \(wifi.snr) dB · \(Int(wifi.txRateMbps.rounded())) Mbps",
                state: st
            ))
            items.append(CheckItem(
                name: "Wi-Fi 加密",
                detail: wifi.security.rawValue,
                state: wifi.security.isInsecure ? .warn : .ok
            ))
        }

        if let snap {
            if snap.proxyVPN.hasActiveTunnelOrProxy {
                let conflict = captive.needsLogin || !captive.isOnline
                items.append(CheckItem(
                    name: "代理 / VPN",
                    detail: conflict
                        ? "\(snap.proxyVPN.summaryLabel)（认证受阻时建议临时关闭）"
                        : snap.proxyVPN.summaryLabel,
                    state: conflict ? .warn : .ok
                ))
            } else {
                items.append(CheckItem(name: "代理 / VPN", detail: "直连（无系统代理或 VPN）", state: .ok))
            }
        }

        items.append(CheckItem(
            name: "本地数据库",
            detail: model.hasStore ? "SQLite 正常" : "未打开，历史事件不可用",
            state: model.hasStore ? .ok : .fail
        ))

        return items
    }

    private var unmanagedSelfCheckCard: some View {
        Card(title: "公共网络自检", icon: "clipboard.check", trailing: {
            HStack(spacing: 8) {
                if model.effectiveCaptiveState.needsLogin {
                    Button("打开认证页") { model.openCaptivePortal() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                }
                Button {
                    model.recheckInternetNow()
                } label: {
                    Label(model.isProbingInternet ? "检测中…" : "重新检测", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(model.isProbingInternet || !model.enableCaptiveProbe)
            }
        }) {
            VStack(spacing: 8) {
                ForEach(unmanagedCheckItems) { item in
                    HStack(spacing: 8) {
                        Image(systemName: item.icon)
                            .foregroundStyle(item.tint)
                        Text(item.name)
                            .font(.callout.weight(.medium))
                        Spacer()
                        Text(item.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private var unmanagedNetworkParamsCard: some View {
        let snap = model.localNetwork
        return Card(title: "网络参数与门户线索", icon: "doc.text.magnifyingglass") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                GridRow {
                    Text("本机 IP").foregroundStyle(.secondary)
                    if let ip = snap?.localIPv4 { CopyableText(text: ip) } else { Text("—") }
                }
                GridRow {
                    Text("默认网关").foregroundStyle(.secondary)
                    if let gw = snap?.gatewayIP { CopyableText(text: gw) } else { Text("—") }
                }
                GridRow {
                    Text("子网掩码").foregroundStyle(.secondary)
                    Text(snap?.subnetMask ?? "—").font(.callout.monospacedDigit())
                }
                GridRow {
                    Text("DNS").foregroundStyle(.secondary)
                    Text(snap?.dnsServers.isEmpty == false ? snap!.dnsServers.joined(separator: ", ") : "—")
                        .font(.callout.monospaced())
                        .lineLimit(2)
                }
                if let dhcp = snap?.dhcp {
                    if let srv = dhcp.dhcpServer {
                        GridRow {
                            Text("DHCP 服务器").foregroundStyle(.secondary)
                            Text(srv).font(.callout.monospacedDigit())
                        }
                    }
                    if let rem = dhcp.remainingSeconds() {
                        GridRow {
                            Text("DHCP 剩余").foregroundStyle(.secondary)
                            Text(Fmt.remaining(rem)).font(.callout.monospacedDigit())
                        }
                    }
                }
                if let stage = snap?.captiveHint?.stage {
                    GridRow {
                        Text("系统认证阶段").foregroundStyle(.secondary)
                        let waiting = snap?.captiveHint?.waitingOnUI == true ? "（等待登录操作）" : ""
                        Text("\(stage)\(waiting)")
                    }
                }
                if let apiURL = snap?.captiveAPIURL {
                    GridRow {
                        Text("门户 API").foregroundStyle(.secondary)
                        Text(apiURL.host ?? apiURL.absoluteString)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                    }
                }
                GridRow {
                    Text("已配置家庭路由").foregroundStyle(.secondary)
                    Text(model.currentHost)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
        }
    }

    private var unmanagedSecurityAuditCard: some View {
        Card(title: "安全与隐私体检", icon: "checkmark.shield") {
            let checks = model.localNetwork?.securityChecks ?? []
            if checks.isEmpty {
                Text("暂无可评估的网络信息")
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

    // MARK: - 受管模式自检（原样保留）

    private var checkItems: [CheckItem] {
        var items: [CheckItem] = []
        if model.connectionState.isLive, let info = model.routerInfo {
            items.append(CheckItem(name: "路由器连接",
                                   detail: "已连接 · \(info.vendor) \(info.model ?? "")", state: .ok))
        } else {
            // 带上真实归因（密码没设置 / 不正确 / 连不上…）与技术细节，不再只有笼统的"失败"
            let issue = model.connectionIssue
            items.append(CheckItem(name: "路由器连接",
                                   detail: issue.map { "\($0.title) · \($0.technicalDetail ?? $0.explanation)" }
                                       ?? model.connectionState.label,
                                   state: .fail))
        }
        if model.status.wanConnected, model.connectionState.isLive {
            items.append(CheckItem(name: "WAN 出口",
                                   detail: "\(model.status.wanProto ?? "—") · \(model.status.wanIP ?? "—")", state: .ok))
        } else {
            items.append(CheckItem(name: "WAN 出口", detail: "未连接", state: .fail))
        }
        if model.useMock {
            items.append(CheckItem(name: "管理密码", detail: "Mock 模式无需密码", state: .ok))
        } else {
            // 区分「没存」与「存了但读不出来」：后者多半是重新打包后签名变了
            let (detail, state): (String, CheckItem.State) = switch keychain {
            case .password: ("已存入 Keychain", .ok)
            case .notFound: ("未保存，请在设置中填写", .warn)
            case .accessDenied: ("钥匙串拒绝访问（App 重新签名后常见），请在设置中重新保存密码", .warn)
            case .failed: ("钥匙串读取失败，请在设置中重新保存密码", .warn)
            }
            items.append(CheckItem(name: "管理密码", detail: detail, state: state))
        }
        items.append(CheckItem(name: "本地数据库",
                               detail: model.hasStore ? "SQLite 正常" : "未打开，历史数据不可用",
                               state: model.hasStore ? .ok : .fail))
        if let latest = data.latestSample {
            let age = Date().timeIntervalSince(latest)
            // 样本批量落盘（每 ~30 条一 flush），DB 里最新样本天然滞后若干轮
            if age < model.pollInterval * 10 {
                items.append(CheckItem(name: "采样管线",
                                       detail: "最近样本 \(Int(age)) 秒前", state: .ok))
            } else {
                items.append(CheckItem(name: "采样管线",
                                       detail: "样本滞后 \(Int(age)) 秒（轮询可能异常）", state: .warn))
            }
        } else {
            items.append(CheckItem(name: "采样管线", detail: "暂无样本（等待积累）", state: .warn))
        }
        if data.eventCount24h > 0 || !model.events.isEmpty {
            items.append(CheckItem(name: "事件流",
                                   detail: "近 24h 记录 \(data.eventCount24h) 条", state: .ok))
        } else {
            items.append(CheckItem(name: "事件流", detail: "暂无事件记录", state: .warn))
        }
        return items
    }

    private var selfCheckCard: some View {
        Card(title: "自检", icon: "clipboard.check") {
            VStack(spacing: 8) {
                ForEach(checkItems) { item in
                    HStack(spacing: 8) {
                        Image(systemName: item.icon)
                            .foregroundStyle(item.tint)
                        Text(item.name)
                            .font(.callout.weight(.medium))
                        Spacer()
                        Text(item.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: WAN 可用性

    private var wanCard: some View {
        Card(title: wanTitle, icon: "checkmark.seal") {
            if let avail = data.wan.availability {
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    StatTile(value: String(format: "%.1f%%", avail), label: "在线率", tint: Theme.online)
                    StatTile(value: "\(data.wan.outages)", label: "断连次数")
                    StatTile(value: duration(data.wan.downSeconds), label: "累计断连",
                             tint: data.wan.outages > 0 ? .orange : .primary)
                    Spacer()
                }
            } else {
                Text("窗口内没有事件记录（事件仅在 App 运行时产生）")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
            }
        }
    }

    private var wanTitle: String {
        let h = data.wan.windowHours
        guard h > 0 else { return "WAN 可用性（近 24 小时）" }
        if h < 23.9 { return String(format: "WAN 可用性（观测 %.1f 小时）", h) }
        return "WAN 可用性（近 24 小时）"
    }

    private func duration(_ seconds: Double) -> String {
        if seconds < 1 { return "<1 秒" }
        return Duration.seconds(seconds).formatted(.units(width: .narrow))
    }

    // MARK: 频段分布

    private var radioCard: some View {
        Card(title: "双频分布（在线）", icon: "wifi") {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                StatTile(value: "\(count { $0.device.wifiBand == .band2G4 })", label: "2.4GHz", tint: .orange)
                StatTile(value: "\(count { $0.device.wifiBand == .band5G })", label: "5GHz", tint: Theme.down)
                StatTile(value: "\(count { $0.device.connectionType == .wired })", label: "有线", tint: .indigo)
                StatTile(value: "\(count { $0.device.connectionType == .wifiGuest })", label: "访客", tint: .secondary)
                Spacer()
            }
        }
    }

    private func count(_ predicate: (DeviceRegistry.Record) -> Bool) -> Int {
        model.devices.filter { $0.device.isOnline && predicate($0) }.count
    }

    // MARK: 每小时流量

    private var hourlyCard: some View {
        Card(title: "WAN 流量分布（按小时 · 近 24h）", icon: "chart.bar.xaxis") {
            VStack(alignment: .leading, spacing: 8) {
                if data.hourly.isEmpty {
                    Text("正在积累数据…（仅覆盖 AirScope 运行时段）")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
                } else {
                    Chart(data.hourly) { b in
                        BarMark(x: .value("小时", b.hourStart, unit: .hour),
                                y: .value("下行 MB", Double(b.downBytes) / 1_000_000))
                            .foregroundStyle(Theme.down.gradient)
                        BarMark(x: .value("小时", b.hourStart, unit: .hour),
                                y: .value("上行 MB", Double(b.upBytes) / 1_000_000))
                            .foregroundStyle(Theme.up.gradient)
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .hour, count: 3)) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let date = value.as(Date.self) {
                                    Text(date.formatted(.dateTime.hour().minute()))
                                        .font(.caption2)
                                }
                            }
                        }
                    }
                    .chartYAxis {
                        AxisMarks { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let v = value.as(Double.self) {
                                    Text(v >= 1 ? String(format: "%.0f MB", v) : String(format: "%.1f MB", v))
                                        .font(.caption2)
                                }
                            }
                        }
                    }
                    .chartLegend(.hidden)
                    .frame(height: 150)
                    Text("由每设备采样积分聚合（≈WAN），仅覆盖 App 运行时段；空档 = 未运行。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: 网关/管理口延迟（受管与非受管共用）

    private var latencyCard: some View {
        let target = model.latencyTargetHost ?? "无网关"
        let titlePrefix = model.isUnmanagedMode ? "当前网关延迟" : "管理口延迟"
        return Card(title: "\(titlePrefix)（\(target)）", icon: "speedometer") {
            VStack(alignment: .leading, spacing: 8) {
                if let s = model.latency.stats() {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text("最小 \(String(format: "%.1f", s.min)) ms")
                        Text("平均 \(String(format: "%.1f", s.avg)) ms")
                        Text("最大 \(String(format: "%.1f", s.max)) ms")
                        Spacer()
                    }
                    .font(.callout.monospacedDigit())
                    latencyChart
                    if s.failures > 0 {
                        Text("探测失败 \(s.failures)/\(model.latency.samples.count) 次（超时或拒绝）")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                } else if model.latencyTargetHost == nil {
                    Text("当前未检测到默认网关，无法测量局域网延迟。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
                } else if model.latency.samples.isEmpty {
                    Text("探测中…（每 5 秒直连测一次局域网网关延迟，绕过代理，离开本页即停）")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
                } else {
                    Text("网关未响应 HTTP/53/443 探测（部分酒店网关可能屏蔽了局域网端口访问）")
                        .font(.callout)
                        .foregroundStyle(Theme.warn)
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
                }
            }
        }
    }

    private var latencyChart: some View {
        let points = model.latency.samples.suffix(40).compactMap { p -> (Date, Double)? in
            guard let ms = p.ms else { return nil }
            return (p.at, ms)
        }
        return Chart(points, id: \.0) { p in
            LineMark(x: .value("时间", p.0), y: .value("ms", p.1))
                .foregroundStyle(Theme.down)
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing) { value in
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(String(format: "%.0f", v)).font(.caption2)
                    }
                }
            }
        }
        .frame(height: 60)
    }

    // MARK: 掉线统计 + 新面孔

    private var flappingCard: some View {
        Card(title: "频繁掉线（近 24h）", icon: "arrow.down.circle") {
            let top = data.offlineCounts.prefix(4)
            if top.isEmpty {
                Text("无设备掉线记录")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(top), id: \.name) { item in
                        HStack {
                            Text(item.name)
                                .font(.callout)
                                .lineLimit(1)
                            Spacer()
                            Text("掉线 \(item.count) 次")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(item.count >= 5 ? .orange : .secondary)
                        }
                    }
                }
            }
        }
    }

    private var newDevicesCard: some View {
        Card(title: "新面孔（24h 内首次发现）", icon: "sparkles") {
            let cutoff = Date().addingTimeInterval(-86_400)
            let fresh = model.devices.filter { $0.firstSeen >= cutoff }
            if fresh.isEmpty {
                Text("没有新设备")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(fresh.prefix(6)) { record in
                        HStack(spacing: 8) {
                            DeviceIconBlock(record: record, size: 26)
                            Text(record.displayName)
                                .font(.callout)
                                .lineLimit(1)
                            Spacer()
                            Text("发现于 \(record.firstSeen.formatted(.dateTime.hour().minute().second()))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

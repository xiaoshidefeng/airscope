import SwiftUI
import Charts
import AirScopeKit

/// 诊断页：自检清单 + WAN 可用性 + 每小时流量分布 + 频段分布 +
/// 掉线统计 + 新面孔 + 管理口延迟探测。全部基于本地数据（SQLite + 内存状态），
/// 观测不到的时段如实说明，不编造覆盖率。
struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @State private var data = AppModel.DiagnosticsData()
    @State private var hasKeychain = false

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gap) {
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
        hasKeychain = KeychainStore.load() != nil
    }

    // MARK: 自检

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

    private var checkItems: [CheckItem] {
        var items: [CheckItem] = []
        if model.connectionState.isLive, let info = model.routerInfo {
            items.append(CheckItem(name: "路由器连接",
                                   detail: "已连接 · \(info.vendor) \(info.model ?? "")", state: .ok))
        } else {
            items.append(CheckItem(name: "路由器连接",
                                   detail: model.connectionState.label, state: .fail))
        }
        if model.status.wanConnected {
            items.append(CheckItem(name: "WAN 出口",
                                   detail: "\(model.status.wanProto ?? "—") · \(model.status.wanIP ?? "—")", state: .ok))
        } else {
            items.append(CheckItem(name: "WAN 出口", detail: "未连接", state: .fail))
        }
        if model.useMock {
            items.append(CheckItem(name: "管理密码", detail: "Mock 模式无需密码", state: .ok))
        } else if hasKeychain {
            items.append(CheckItem(name: "管理密码", detail: "已存入 Keychain", state: .ok))
        } else {
            items.append(CheckItem(name: "管理密码", detail: "未保存，请在设置中填写", state: .warn))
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

    // MARK: 管理口延迟

    private var latencyCard: some View {
        Card(title: "管理口延迟（\(model.currentHost)）", icon: "speedometer") {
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
                } else if model.latency.samples.isEmpty {
                    Text("探测中…（每 5 秒向路由器管理口发一次 HTTP 请求，2 秒超时；离开本页即停）")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
                } else {
                    Text("全部探测失败：路由器管理口不可达")
                        .font(.callout)
                        .foregroundStyle(.red)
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
                            DeviceIcon(record: record)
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

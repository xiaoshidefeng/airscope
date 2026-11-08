import SwiftUI
import Charts
import AirScopeKit

/// 设备详情：头部（快操作）→ 流量概况（实时+会话累计+占比）→ 流量历史
/// （区间累计/峰值/均值）→ 连接信息 + 命名图标 → 相关事件。
struct DeviceDetailView: View {
    @Environment(AppModel.self) private var model
    let record: DeviceRegistry.Record

    @State private var showRename = false

    enum HistoryRange: String, CaseIterable, Identifiable {
        case hour1 = "1 小时"
        case hour24 = "24 小时"
        case days7 = "7 天"
        var id: String { rawValue }
        var window: TimeInterval {
            switch self {
            case .hour1: 3600
            case .hour24: 86_400
            case .days7: 7 * 86_400
            }
        }
    }
    @State private var range: HistoryRange = .hour1
    @State private var samples: [AppModel.SamplePoint] = []

    private var totals: TrafficAccumulator.Total? {
        model.deviceTotals[record.device.mac.raw]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gap) {
                header
                metricsCard
                historyCard
                // 详情区较窄时（分隔条拖宽/窗口小）并排会挤爆 Grid，放不下自动堆叠
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Theme.gap) {
                        connectionCard
                        identityCard
                    }
                    VStack(spacing: Theme.gap) {
                        connectionCard
                        identityCard
                    }
                }
                deviceEventsCard
            }
            .padding(Theme.pagePadding)
        }
        .navigationTitle(record.displayName)
        .sheet(isPresented: $showRename) {
            RenameSheet(record: record) { newName in
                model.setAlias(newName, for: record)
                showRename = false
            } onCancel: {
                showRename = false
            }
        }
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(iconTint.opacity(0.14))
                DeviceIcon(record: record)
                    .font(.system(size: 30))
                    .frame(width: 40)
            }
            .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(record.displayName)
                        .font(.title2.weight(.bold))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        StatusDot(color: record.device.isOnline ? Theme.online : Theme.offline)
                        Text(record.device.isOnline ? "在线" : "离线")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    if let ip = record.device.ip {
                        Chip(text: ip, systemImage: "number")
                    }
                    Chip(text: connectionLabel,
                         systemImage: record.device.connectionType == .wired ? "cable.connector" : "wifi")
                    if record.device.mac.isRandomized {
                        Chip(text: "随机 MAC", systemImage: "eye.slash")
                    }
                }
                Text("首次发现 \(record.firstSeen.formatted(.dateTime.month().day().hour().minute())) · 最近在线 \(Fmt.relative(record.lastSeen))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("重新命名…") { showRename = true }
                Button("复制 IP 地址") {
                    if let ip = record.device.ip { Pasteboard.copy(ip) }
                }
                Button("复制 MAC 地址") { Pasteboard.copy(record.device.mac.display) }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(Theme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.corner))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner).strokeBorder(.quaternary, lineWidth: 1))
    }

    private var iconTint: Color {
        guard record.device.isOnline else { return .secondary }
        return record.device.connectionType == .wired ? .indigo : .accentColor
    }

    // MARK: 流量概况

    private var metricsCard: some View {
        Card(title: "流量概况", icon: "speedometer") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    metric("当前下行", Fmt.bps(record.device.downloadSpeed), tint: Theme.down)
                    Divider().frame(height: 34)
                    metric("当前上行", Fmt.bps(record.device.uploadSpeed), tint: Theme.up)
                    Divider().frame(height: 34)
                    metric("会话累计 ↓", Fmt.bytes(totals?.downloadBytes ?? 0), tint: .primary)
                    Divider().frame(height: 34)
                    metric("会话累计 ↑", Fmt.bytes(totals?.uploadBytes ?? 0), tint: .primary)
                }
                if shareOfWan > 0 {
                    Text("当前占 WAN 下行约 \(shareOfWan)%")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var shareOfWan: Int {
        guard let down = record.device.downloadSpeed, down > 0,
              model.totalDown > 0 else { return 0 }
        return max(1, Int((Double(down) / Double(model.totalDown) * 100).rounded()))
    }

    private func metric(_ label: String, _ value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(size: 19, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .monospacedDigit()
                .lineLimit(1)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
    }

    // MARK: 流量历史

    private var historyCard: some View {
        Card(title: "流量历史", icon: "chart.xyaxis.line") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("", selection: $range) {
                        ForEach(HistoryRange.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                    Spacer()
                    if let s = stats {
                        Text("区间累计 ↓\(Fmt.bytes(Int64(s.down))) ↑\(Fmt.bytes(Int64(s.up)))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if samples.isEmpty {
                    Text("该时段暂无采样数据（App 运行期间持续积累；离线时段不产生样本）")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                } else {
                    SpeedChart(points: samples.map {
                        .init(at: $0.at, downBps: $0.downBps, upBps: $0.upBps)
                    })
                    .frame(height: 150)
                }
                if let s = stats {
                    HStack(spacing: 18) {
                        footerStat("峰值 ↓", Fmt.bps(s.peak))
                        footerStat("平均 ↓", Fmt.bps(s.avg))
                        footerStat("采样点", "\(samples.count)")
                    }
                }
                Text("采样自 AirScope 运行期间（约每 \(Int(model.pollInterval))s 一点）；重启后从零积累。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .task(id: range) {
                while !Task.isCancelled {
                    samples = await model.loadSamples(mac: record.device.mac,
                                                      from: Date().addingTimeInterval(-range.window))
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        }
    }

    private func footerStat(_ label: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold).monospacedDigit())
        }
    }

    /// 峰值 / 平均下行由采样序列直接推导（平均 = 梯形积分 ÷ 时间跨度；
    /// 积分与全局统计共用 TrafficMath 同一断流口径）。
    private var stats: (up: Double, down: Double, peak: Double, avg: Double)? {
        guard samples.count > 1, let first = samples.first, let last = samples.last else { return nil }
        let t = TrafficMath.integrate(samples.map { (at: $0.at, up: $0.upBps, down: $0.downBps) })
        let span = last.at.timeIntervalSince(first.at)
        guard span > 0 else { return nil }
        let peak = samples.map(\.downBps).max() ?? 0
        return (t.up, t.down, peak, t.down / span)
    }

    // MARK: 连接信息 + 命名图标

    private var connectionCard: some View {
        Card(title: "连接信息", icon: "network") {
            infoGrid
        }
    }

    private var infoGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Text("IP 地址").foregroundStyle(.secondary)
                Text(record.device.ip ?? "—").textSelection(.enabled)
            }
            GridRow {
                Text("MAC 地址").foregroundStyle(.secondary)
                Text(record.device.mac.display).font(.body.monospaced()).textSelection(.enabled)
            }
            GridRow {
                Text("连接方式").foregroundStyle(.secondary)
                Text(connectionLabel)
            }
            GridRow {
                Text("路由器主机名").foregroundStyle(.secondary)
                Text(record.device.hostname?.nonEmpty ?? "（未上报）")
            }
            if record.device.mac.isRandomized {
                GridRow {
                    Text("隐私地址").foregroundStyle(.secondary)
                    Label("随机化 MAC，跨网络可能变化", systemImage: "eye.slash")
                        .font(.callout)
                }
            }
        }
        .font(.callout)
    }

    private var identityCard: some View {
        Card(title: "命名与图标", icon: "paintpalette",
             trailing: {
                if record.kindOverride != nil {
                    Button("恢复自动识别") { model.setKind(nil, for: record) }
                        .font(.caption)
                }
             }) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.displayName).font(.callout.weight(.medium))
                        Text(record.alias == nil ? "使用自动命名" : "自定义名称")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button("重新命名…") { showRename = true }
                }
                // 自适应列：宽时一行排开，窄时自动换行，不再撑破卡片
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)],
                          alignment: .leading, spacing: 8) {
                    ForEach(DeviceKind.allCases, id: \.self) { kind in
                        let selected = record.kindOverride == kind
                        Button {
                            model.setKind(kind, for: record)
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: kind.symbol)
                                    .font(.system(size: 15))
                                Text(kind.label).font(.caption2)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 9)
                            .frame(maxWidth: .infinity)
                            .background(selected ? Color.accentColor.opacity(0.18) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5)
                            )
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                    }
                }
            }
        }
    }

    // MARK: 相关事件

    private var deviceEventsCard: some View {
        Card(title: "相关事件", icon: "bell") {
            let evs = Array(model.events.filter { $0.deviceMAC == record.device.mac.raw }.prefix(6))
            if evs.isEmpty {
                Text("暂无该设备的事件记录")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(evs) { e in
                        EventRow(event: e)
                    }
                }
            }
        }
    }

    private var connectionLabel: String {
        var parts: [String] = []
        switch record.device.connectionType {
        case .wired: parts.append("有线")
        case .wifiMain: parts.append("主人 Wi-Fi")
        case .wifiGuest: parts.append("访客 Wi-Fi")
        case .unknown: parts.append("未知")
        }
        if let band = record.device.wifiBand { parts.append(band.rawValue) }
        return parts.joined(separator: " · ")
    }
}

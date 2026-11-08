import SwiftUI
import Charts
import AirScopeKit

/// 设备页（核心页面）：搜索 + 在线/离线分组 + 排序 + 右键/双击改名 + 详情下钻。
/// 列表选中态挂在共享 AppModel 上，其他页面点击设备会直接落到这里。
struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var showOffline = true
    @State private var sort: DeviceSort = .name
    @State private var renameTarget: DeviceRegistry.Record?

    enum DeviceSort: String, CaseIterable, Identifiable {
        case name = "名称"
        case downSpeed = "实时速率"
        case sessionTotal = "会话累计"
        var id: String { rawValue }
    }

    private var filtered: [DeviceRegistry.Record] {
        let base = showOffline ? model.devices : model.devices.filter { $0.device.isOnline }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { matchesQuery($0, q) }
    }

    private var onlineSorted: [DeviceRegistry.Record] {
        let online = filtered.filter { $0.device.isOnline }
        switch sort {
        case .name:
            return online.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        case .downSpeed:
            return online.sorted { ($0.device.downloadSpeed ?? 0) > ($1.device.downloadSpeed ?? 0) }
        case .sessionTotal:
            return online.sorted {
                (model.deviceTotals[$0.id]?.downloadBytes ?? 0) > (model.deviceTotals[$1.id]?.downloadBytes ?? 0)
            }
        }
    }

    private var offlineSorted: [DeviceRegistry.Record] {
        filtered.filter { !$0.device.isOnline }
            .sorted { $0.lastSeen > $1.lastSeen }
    }

    private func matchesQuery(_ record: DeviceRegistry.Record, _ q: String) -> Bool {
        if record.displayName.lowercased().contains(q) { return true }
        if record.device.hostname?.lowercased().contains(q) == true { return true }
        if record.device.ip?.contains(q) == true { return true }
        if record.device.mac.display.contains(q) { return true }
        return false
    }

    var body: some View {
        @Bindable var model = model
        // 主从分栏用 HSplitView：嵌套 NavigationSplitView 的内层列会被压到
        // 最小宽度，行内容坍缩成截断文本。
        HSplitView {
            List(selection: $model.selectedDeviceMAC) {
                Section("在线 · \(onlineSorted.count)") {
                    ForEach(onlineSorted) { row($0) }
                }
                if !offlineSorted.isEmpty && showOffline {
                    Section("离线 · \(offlineSorted.count)") {
                        ForEach(offlineSorted) { row($0) }
                    }
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $query, placement: .toolbar, prompt: "搜索名称 / IP / MAC")
            .frame(minWidth: 250, idealWidth: 290)
            .overlay {
                if model.devices.isEmpty {
                    ContentUnavailableView(
                        "还没有设备数据",
                        systemImage: "laptopcomputer.and.iphone",
                        description: Text(model.connectionState.isLive ? "正在等待首轮扫描…" : "请先连接路由器（见设置）"))
                }
            }
            Group {
                if let mac = model.selectedDeviceMAC,
                   let record = model.devices.first(where: { $0.device.mac.raw == mac }) {
                    // .id：换设备时重建视图，采样/滚动等状态从零开始
                    DeviceDetailView(record: live(record))
                        .id(record.device.mac.raw)
                } else {
                    ContentUnavailableView("选择一台设备", systemImage: "sidebar.right",
                                           description: Text("左侧选择设备查看速率、累计与流量历史；双击可重命名"))
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 10) {
                    Picker("排序", selection: $sort) {
                        ForEach(DeviceSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .labelsHidden()
                    .fixedSize()
                    Toggle("显示离线", isOn: $showOffline)
                        .toggleStyle(.checkbox)
                        .font(.callout)
                }
            }
        }
        .navigationTitle("设备")
        .sheet(item: $renameTarget) { record in
            RenameSheet(record: live(record)) { newName in
                model.setAlias(newName, for: record)
                renameTarget = nil
            } onCancel: {
                renameTarget = nil
            }
        }
    }

    private func row(_ r: DeviceRegistry.Record) -> some View {
        let record = live(r)
        return DeviceRow(record: record)
            .contextMenu {
                Button("重新命名…") { renameTarget = record }
                Menu("图标设为…") {
                    ForEach(DeviceKind.allCases, id: \.self) { kind in
                        Button {
                            model.setKind(kind, for: record)
                        } label: {
                            Label(kind.label, systemImage: kind.symbol)
                        }
                    }
                    Divider()
                    Button("自动识别") { model.setKind(nil, for: record) }
                }
            }
            .onTapGesture(count: 2) { renameTarget = record }
            .tag(record.device.mac.raw)
    }

    /// 绑定实时数据：列表行显示时 record 可能已更新。
    private func live(_ r: DeviceRegistry.Record) -> DeviceRegistry.Record {
        model.devices.first { $0.device.mac.raw == r.device.mac.raw } ?? r
    }
}

extension DeviceKind {
    var symbol: String {
        switch self {
        case .computer: "desktopcomputer"
        case .phone: "iphone"
        case .tablet: "ipad.landscape"
        case .television: "tv"
        case .gamingConsole: "gamecontroller"
        case .iot: "cpu"
        case .router: "airport.extreme"
        case .unknown: "questionmark.square.dashed"
        }
    }

    var label: String {
        switch self {
        case .computer: "电脑"
        case .phone: "手机"
        case .tablet: "平板"
        case .television: "电视"
        case .gamingConsole: "游戏机"
        case .iot: "智能设备"
        case .router: "路由器"
        case .unknown: "未知"
        }
    }
}

/// 重命名弹窗。
struct RenameSheet: View {
    let record: DeviceRegistry.Record
    let onSave: (String) -> Void
    let onCancel: () -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Text("重新命名").font(.headline)
            Text("当前：\(record.displayName) · \(record.device.mac.display)")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("自定义名称（留空恢复默认）", text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onAppear { draft = record.alias ?? "" }
                .onSubmit { onSave(draft) }
            HStack {
                Button("取消", action: onCancel)
                Button("保存") { onSave(draft) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 360)
        .onAppear { focused = true }
    }
}

/// 设备列表行：图标 + 名称/元信息 + 实时速率（下行蓝/上行绿）+ 状态点。
struct DeviceRow: View {
    let record: DeviceRegistry.Record

    var body: some View {
        HStack(spacing: 10) {
            DeviceIcon(record: record)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(record.displayName)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if record.alias != nil {
                        Image(systemName: "pencil.line")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                HStack(spacing: 5) {
                    if record.device.mac.isRandomized {
                        Image(systemName: "eye.slash")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Text(record.device.ip ?? "—")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let band = record.device.wifiBand {
                        Chip(text: band.rawValue)
                    } else if record.device.connectionType == .wired {
                        Chip(text: "有线", systemImage: "cable.connector")
                    }
                }
            }
            Spacer()
            if record.device.isOnline {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("↓\(Fmt.bps(record.device.downloadSpeed))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.down.opacity(0.85))
                    Text("↑\(Fmt.bps(record.device.uploadSpeed))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.up.opacity(0.85))
                }
                StatusDot(color: Theme.online)
            } else {
                Text(Fmt.relative(record.lastSeen) + " 在线")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                StatusDot(color: Theme.offline.opacity(0.4))
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 设备详情（下钻终点）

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
                    Chart(samples) { p in
                        AreaMark(x: .value("时间", p.at), y: .value("下行", p.downBps))
                            .foregroundStyle(Theme.down.gradient.opacity(0.3))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("时间", p.at), y: .value("下行", p.downBps))
                            .foregroundStyle(Theme.down)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("时间", p.at), y: .value("上行", p.upBps))
                            .foregroundStyle(Theme.up)
                            .interpolationMethod(.monotone)
                    }
                    .chartYAxis {
                        AxisMarks { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let v = value.as(Double.self) {
                                    Text(Fmt.bps(v)).font(.caption2)
                                }
                            }
                        }
                    }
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

    /// 峰值 / 平均下行由采样序列直接推导（平均 = 梯形积分 ÷ 时间跨度）。
    private var stats: (up: Double, down: Double, peak: Double, avg: Double)? {
        guard samples.count > 1, let first = samples.first, let last = samples.last else { return nil }
        let t = integrate(samples)
        let span = last.at.timeIntervalSince(first.at)
        guard span > 0 else { return nil }
        let peak = samples.map(\.downBps).max() ?? 0
        return (t.up, t.down, peak, t.down / span)
    }

    private func integrate(_ points: [AppModel.SamplePoint]) -> (up: Double, down: Double) {
        guard points.count > 1 else { return (0, 0) }
        var up = 0.0, down = 0.0
        for i in 1..<points.count {
            let dt = points[i].at.timeIntervalSince(points[i - 1].at)
            guard dt > 0, dt < 300 else { continue }
            up += (points[i].upBps + points[i - 1].upBps) / 2 * dt
            down += (points[i].downBps + points[i - 1].downBps) / 2 * dt
        }
        return (up, down)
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
                        HStack(spacing: 8) {
                            Image(systemName: e.icon)
                                .foregroundStyle(e.kind == .deviceOnline || e.kind == .wanUp ? Theme.online : .orange)
                            Text("\(e.kind.rawValue) · \(e.deviceName)")
                                .font(.callout)
                                .lineLimit(1)
                            Spacer()
                            Text(e.at.formatted(.dateTime.hour().minute().second()))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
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

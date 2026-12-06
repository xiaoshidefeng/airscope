import SwiftUI
import Charts
import AirScopeKit

/// 设备页（核心页面）：
/// - 受管模式：搜索 + 在线/离线分组 + 排序 + 右键/双击改名 + 详情下钻
/// - 非受管模式（酒店/公共 Wi-Fi）：诚实说明为何无局域网他机列表 + 本机完整连接档案 + 历史受管设备归档（只读参考）
struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettingsAction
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
        if model.isUnmanagedMode {
            unmanagedDevicesBody
                .navigationTitle("设备")
        } else {
            managedDevicesBody
        }
    }

    // MARK: - 非受管模式设备页

    private var unmanagedDevicesBody: some View {
        ScrollView {
            VStack(spacing: Theme.gap) {
                Card(title: "为什么看不到网络里的其他设备？", icon: "info.circle") {
                    VStack(alignment: .leading, spacing: 8) {
                        if let issue = model.routerUnavailableIssue {
                            // 路由器没连上（如密码没设置）：说真实原因，不套用"酒店 Wi-Fi"的说法
                            Text("路由器尚未连接，暂时只能观测本机。AirScope 只读取 macOS 本地网络状态，不向路由器后台发请求。")
                                .font(.callout)
                            Text(issue.explanation)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("当前处于非受管网络（如酒店、机场或咖啡馆的网页认证 Wi-Fi），AirScope 只能观测本机网络状态。")
                                .font(.callout)
                            VStack(alignment: .leading, spacing: 4) {
                                Label("无路由器后台管理接口，无法读取全网在线终端表。", systemImage: "wifi.router")
                                Label("公共 Wi-Fi 通常开启了客户端隔离（AP Isolation），同网段设备互不可见。", systemImage: "shield.lefthalf.filled")
                                Label("AirScope 坚持只读与隐私边界，不对公共网络进行侵入式扫描。", systemImage: "hand.raised")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 10) {
                            // 凭据问题的修复入口是主按钮：比"连回路由器"更可能一步解决
                            if let issue = model.routerUnavailableIssue, issue.fix == .enterPassword {
                                Button {
                                    openSettingsWindow(openSettingsAction)
                                } label: {
                                    Label(issue.actionTitle, systemImage: "key")
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            Button {
                                model.tryReconnectManagedRouter()
                            } label: {
                                Label("尝试连回受管路由器", systemImage: "arrow.clockwise")
                            }
                            .controlSize(.small)
                            .disabled(model.isConnectingToRouter)
                            Spacer()
                        }
                        .padding(.top, 2)
                    }
                }

                thisMacCard

                if !model.devices.isEmpty {
                    Card(title: "历史受管网络档案（\(model.devices.count) 台 · 当前网络不可观测）",
                         icon: "clock.arrow.circlepath") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(model.routerUnavailableIssue == nil
                                 ? "以下设备来自你此前连接的家庭/受管路由器历史记录，回到该网络后会自动恢复实时状态。"
                                 : "以下设备来自此前连接受管路由器时的历史记录，路由器重新连上后会自动恢复实时状态。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(model.devices.prefix(8)) { record in
                                HStack(spacing: 10) {
                                    DeviceIconBlock(record: record, size: 26)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(record.displayName)
                                            .font(.callout)
                                            .lineLimit(1)
                                        Text(record.device.mac.display)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.tertiary)
                                    }
                                    Spacer()
                                    Text("上次在线 \(Fmt.relative(record.lastSeen))")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                .opacity(0.75)
                            }
                        }
                    }
                }
            }
            .padding(Theme.pagePadding)
        }
    }

    private var thisMacCard: some View {
        let snap = model.localNetwork
        let hostName = Host.current().localizedName ?? "本机 Mac"
        return Card(title: "当前可观测设备 · 本机", icon: "laptopcomputer") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                        Image(systemName: "laptopcomputer")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(hostName)
                                .font(.headline)
                            StatusCapsule(online: snap?.isConnectedToLAN == true)
                        }
                        HStack(spacing: 6) {
                            if let iface = snap?.primaryInterface {
                                Chip(text: iface, systemImage: snap?.isWiFi == true ? "wifi" : "cable.connector")
                            }
                            if let rnd = snap?.isMACRandomized {
                                Chip(text: rnd ? "私有随机 MAC" : "硬件 MAC",
                                     systemImage: rnd ? "eye.slash" : "exclamationmark.shield")
                            }
                            if let band = snap?.wifi?.band {
                                Chip(text: band.rawValue)
                            }
                        }
                    }
                    Spacer()
                    SpeedPair(down: model.activeDownBps, up: model.activeUpBps)
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("本机 IP").foregroundStyle(.secondary)
                        if let ip = snap?.localIPv4 {
                            CopyableText(text: ip)
                        } else { Text("—") }
                    }
                    GridRow {
                        Text("网卡 MAC").foregroundStyle(.secondary)
                        if let mac = snap?.localMAC {
                            CopyableText(text: mac.display)
                        } else { Text("—") }
                    }
                    GridRow {
                        Text("默认网关").foregroundStyle(.secondary)
                        if let gw = snap?.gatewayIP {
                            CopyableText(text: gw)
                        } else { Text("—") }
                    }
                    if let sample = model.localTraffic {
                        GridRow {
                            Text("本会话累计").foregroundStyle(.secondary)
                            Text("↓\(Fmt.bytes(sample.sessionDownBytes))  ↑\(Fmt.bytes(sample.sessionUpBytes))")
                                .font(.callout.monospacedDigit())
                        }
                    }
                }
                .font(.callout)
            }
        }
    }

    // MARK: - 受管模式设备页（原样保留）

    private var managedDevicesBody: some View {
        @Bindable var model = model
        // 主从分栏用 HSplitView：嵌套 NavigationSplitView 的内层列会被压到
        // 最小宽度，行内容坍缩成截断文本。
        return HSplitView {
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
                } else if filtered.isEmpty {
                    ContentUnavailableView(
                        "没有匹配的设备",
                        systemImage: "magnifyingglass",
                        description: Text("换个关键词试试，或清空搜索框"))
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

/// 设备列表行：图标块 + 名称/元信息 + 实时速率（下行蓝/上行绿）。
/// 在线/离线由分组标题区分，不再每行重复状态点；离线行整体降透明度。
struct DeviceRow: View {
    let record: DeviceRegistry.Record

    var body: some View {
        HStack(spacing: 10) {
            DeviceIconBlock(record: record, size: 28)
            VStack(alignment: .leading, spacing: 2) {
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
            } else {
                Text(Fmt.relative(record.lastSeen) + " 在线")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .opacity(record.device.isOnline ? 1 : 0.72)
    }
}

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

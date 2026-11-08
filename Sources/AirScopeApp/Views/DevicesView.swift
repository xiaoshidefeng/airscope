import SwiftUI
import AirScopeKit

/// 设备页（核心页面）：搜索 + 在线/离线分组列表 + 详情。
struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var selectedMAC: String?
    @State private var showOffline = true

    private var filtered: [DeviceRegistry.Record] {
        let base = showOffline ? model.devices : model.devices.filter { $0.device.isOnline }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { matchesQuery($0, q) }
    }

    private func matchesQuery(_ record: DeviceRegistry.Record, _ q: String) -> Bool {
        if record.displayName.lowercased().contains(q) { return true }
        if record.device.hostname?.lowercased().contains(q) == true { return true }
        if record.device.ip?.contains(q) == true { return true }
        if record.device.mac.display.contains(q) { return true }
        return false
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(
                get: { selectedMAC },
                set: { selectedMAC = $0 }
            )) {
                let online = filtered.filter(\.device.isOnline)
                let offline = filtered.filter { !$0.device.isOnline }
                Section("在线 · \(online.count)") {
                    ForEach(online) { DeviceRow(record: record($0)) }
                }
                if !offline.isEmpty && showOffline {
                    Section("离线 · \(offline.count)") {
                        ForEach(offline) { DeviceRow(record: record($0)) }
                    }
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $query, placement: .toolbar, prompt: "搜索名称 / IP / MAC")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Toggle("显示离线", isOn: $showOffline)
                        .toggleStyle(.checkbox)
                        .font(.callout)
                }
            }
            .overlay {
                if model.devices.isEmpty {
                    ContentUnavailableView(
                        "还没有设备数据",
                        systemImage: "laptopcomputer.and.iphone",
                        description: Text(model.connectionState.isLive ? "正在等待首轮扫描…" : "请先连接路由器（见设置）"))
                }
            }
        } detail: {
            if let mac = selectedMAC,
               let record = model.devices.first(where: { $0.device.mac.raw == mac }) {
                DeviceDetailView(record: record)
            } else {
                ContentUnavailableView("选择一台设备", systemImage: "sidebar.right",
                                       description: Text("左侧选择设备查看详情"))
            }
        }
        .navigationTitle("设备")
    }

    /// 绑定实时数据：列表行显示时 record 可能已更新。
    private func record(_ r: DeviceRegistry.Record) -> DeviceRegistry.Record {
        model.devices.first { $0.device.mac.raw == r.device.mac.raw } ?? r
    }
}

struct DeviceRow: View {
    let record: DeviceRegistry.Record

    var body: some View {
        HStack(spacing: 10) {
            DeviceIcon(record: record)
            VStack(alignment: .leading, spacing: 1) {
                Text(record.displayName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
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
                        Text(band.rawValue)
                            .font(.caption2)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    } else if record.device.connectionType == .wired {
                        Text("有线")
                            .font(.caption2)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
            Spacer()
            if record.device.isOnline {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("↓\(Fmt.bps(record.device.downloadSpeed))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("↑\(Fmt.bps(record.device.uploadSpeed))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                StatusDot(color: .green)
            } else {
                Text(Fmt.relative(record.lastSeen) + " 在线")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                StatusDot(color: .gray.opacity(0.4))
            }
        }
        .tag(record.device.mac.raw)
        .padding(.vertical, 2)
    }
}

/// 设备详情：基础信息 + 实时速率 + 会话累计 + 别名设置。
struct DeviceDetailView: View {
    @Environment(AppModel.self) private var model
    let record: DeviceRegistry.Record
    @State private var aliasDraft = ""
    @FocusState private var aliasFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                header
                HStack(spacing: 16) {
                    Card(title: "实时速率") {
                        SpeedPair(down: record.device.downloadSpeed, up: record.device.uploadSpeed)
                        Text("会话累计 ↓\(Fmt.bytes(model.deviceTotals[record.device.mac.raw]?.downloadBytes ?? 0)) ↑\(Fmt.bytes(model.deviceTotals[record.device.mac.raw]?.uploadBytes ?? 0))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Card(title: "连接") {
                        infoGrid
                    }
                }
                Card(title: "身份") {
                    aliasEditor
                }
            }
            .padding(20)
        }
        .navigationTitle(record.displayName)
    }

    private var header: some View {
        HStack(spacing: 14) {
            DeviceIcon(record: record)
                .font(.system(size: 40))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(record.displayName).font(.title2.weight(.semibold))
                    StatusDot(color: record.device.isOnline ? .green : .gray)
                    Text(record.device.isOnline ? "在线" : "离线")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text("首次发现 \(record.firstSeen.formatted(.dateTime.month().day().hour().minute())) · 最近在线 \(Fmt.relative(record.lastSeen))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary, lineWidth: 1))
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

    private var aliasEditor: some View {
        HStack {
            TextField("自定义名称（留空恢复默认）", text: $aliasDraft)
                .textFieldStyle(.roundedBorder)
                .focused($aliasFocused)
                .onAppear { aliasDraft = record.alias ?? "" }
            Button("保存") {
                model.setAlias(aliasDraft, for: record)
                aliasFocused = false
            }
            .disabled(aliasDraft == (record.alias ?? ""))
        }
    }
}

import SwiftUI
import Charts
import AirScopeKit

/// 流量页：WAN 速率 + 趋势 + 设备排行。排行行可点击下钻到设备详情。
struct TrafficView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gap) {
                HStack(spacing: Theme.gap) {
                    Card(title: "当前下行", icon: "arrow.down") {
                        StatTile(value: Fmt.bps(model.totalDown), label: "WAN ↓", tint: Theme.down)
                    }
                    Card(title: "当前上行", icon: "arrow.up") {
                        StatTile(value: Fmt.bps(model.totalUp), label: "WAN ↑", tint: Theme.up)
                    }
                    Card(title: "说明", icon: "info.circle") {
                        Text("此路由器固件不提供累计流量计数器。\n图表与排行均为 AirScope 运行期间的观测值。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Card(title: wanTrendTitle, icon: "chart.xyaxis.line") {
                    Chart(model.wanHistory.all, id: \.at) { p in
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
                    .frame(height: 180)
                }

                Card(title: "设备排行（会话累计下行）", icon: "chart.bar.fill") {
                    deviceRankingChart
                    deviceRankingList
                }
            }
            .padding(Theme.pagePadding)
        }
        .navigationTitle("流量")
    }

    private var wanTrendTitle: String {
        let minutes = max(1, Int(Date().timeIntervalSince(model.wanHistory.all.first?.at ?? Date()) / 60))
        return "WAN 趋势（运行 \(minutes) 分钟以来）"
    }

    private struct RankItem: Identifiable {
        let id: String
        let name: String
        let down: Int64
        let up: Int64
    }

    /// 会话累计排行（前 8），柱状 + 列表两种视图。
    private var ranking: [RankItem] {
        model.deviceTotals
            .compactMap { mac, total -> RankItem? in
                guard let record = model.devices.first(where: { $0.device.mac.raw == mac }) else { return nil }
                return RankItem(id: mac, name: record.displayName,
                                down: total.downloadBytes, up: total.uploadBytes)
            }
            .sorted { $0.down > $1.down }
            .prefix(8)
            .map { $0 }
    }

    private var deviceRankingChart: some View {
        let items = ranking
        return Group {
            if items.isEmpty {
                Text("正在积累数据…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                Chart(items) { item in
                    BarMark(
                        x: .value("累计下行", Double(item.down)),
                        y: .value("设备", item.name)
                    )
                    .foregroundStyle(Theme.down.gradient)
                    .cornerRadius(3)
                    .annotation(position: .trailing) {
                        Text(Fmt.bytes(item.down))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .chartXAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(Fmt.bytes(Int64(v))).font(.caption2)
                            }
                        }
                    }
                }
                .frame(height: CGFloat(max(120, items.count * 34)))
            }
        }
    }

    /// 列表行即下钻入口：点击 → 该设备详情。
    private var deviceRankingList: some View {
        VStack(spacing: 2) {
            ForEach(ranking) { item in
                if let record = model.devices.first(where: { $0.device.mac.raw == item.id }) {
                    ClickableRow(mac: item.id) {
                        DeviceIcon(record: record)
                        Text(record.displayName).font(.callout)
                        Spacer()
                        Text("↓\(Fmt.bytes(item.down)) ↑\(Fmt.bytes(item.up))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// Wi-Fi 页：双频电台状态 + 在线无线客户端（点击下钻）。
struct WiFiView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gap) {
                Card(title: "无线电台", icon: "wifi.router") {
                    if let wifi = model.status.wifi {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
                            GridRow {
                                Text("易展统一 SSID").foregroundStyle(.secondary)
                                Text(wifi.unifiedSSID?.nonEmpty ?? "—")
                            }
                            ForEach(Array(wifi.radios.enumerated()), id: \.offset) { _, radio in
                                GridRow {
                                    Text(radio.band.rawValue).foregroundStyle(.secondary)
                                    HStack(spacing: 8) {
                                        StatusDot(color: radio.enabled ? Theme.online : .gray)
                                        Text(radio.ssid ?? "—")
                                        Text(radio.channel == 0 || radio.channel == nil ? "信道 auto" : "信道 \(radio.channel!)")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .font(.callout)
                    } else {
                        Text("路由器未上报无线信息")
                            .foregroundStyle(.secondary)
                    }
                }

                Card(title: "无线客户端", icon: "iphone.radiowaves.left.and.right") {
                    let wireless = model.devices.filter { $0.device.isOnline && $0.device.connectionType != .wired }
                    if wireless.isEmpty {
                        Text("暂无无线客户端在线")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 2) {
                            ForEach(wireless) { record in
                                ClickableRow(mac: record.id) {
                                    DeviceIcon(record: record)
                                    Text(record.displayName).font(.callout)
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
            .padding(Theme.pagePadding)
        }
        .navigationTitle("Wi-Fi")
    }
}

/// 事件页。设备类事件可点击 → 下钻到对应设备详情。
struct AlertsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(model.events) { event in
            Button {
                if let mac = event.deviceMAC {
                    model.openDevice(mac)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: event.icon)
                        .foregroundStyle(event.kind == .deviceOnline || event.kind == .wanUp ? Theme.online : .orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(event.kind.rawValue) · \(event.deviceName)")
                            .font(.callout)
                            .foregroundStyle(.primary)
                        Text(event.at.formatted(.dateTime.month().day().hour().minute().second()))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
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
        .overlay {
            if model.events.isEmpty {
                ContentUnavailableView("暂无事件", systemImage: "bell",
                                       description: Text("设备上下线、WAN 状态变化会出现在这里；点击设备事件可跳转详情"))
            }
        }
        .navigationTitle("事件")
    }
}

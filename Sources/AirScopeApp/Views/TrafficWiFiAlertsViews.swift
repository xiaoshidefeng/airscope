import SwiftUI
import Charts
import AirScopeKit

/// 流量页：WAN 趋势 + 设备排行。
struct TrafficView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(spacing: 16) {
                    Card(title: "当前下行") {
                        StatTile(value: Fmt.bps(model.totalDown), label: "WAN ↓", tint: .blue)
                    }
                    Card(title: "当前上行") {
                        StatTile(value: Fmt.bps(model.totalUp), label: "WAN ↑", tint: .green)
                    }
                    Card(title: "说明") {
                        Text("此路由器固件不提供累计流量计数器。\n图表与排行均为 AirScope 运行期间的观测值。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Card(title: "WAN 趋势（最近 30 分钟）") {
                    Chart(model.wanHistory.all, id: \.at) { p in
                        LineMark(x: .value("时间", p.at), y: .value("下行", p.downBps))
                            .foregroundStyle(.blue)
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("时间", p.at), y: .value("上行", p.upBps))
                            .foregroundStyle(.green)
                            .interpolationMethod(.monotone)
                    }
                    .frame(height: 180)
                }

                Card(title: "设备排行（会话累计下行）") {
                    let ranking = model.deviceTotals
                        .map { (mac: $0.key, total: $0.value) }
                        .sorted { $0.total.downloadBytes > $1.total.downloadBytes }
                        .prefix(10)
                    if ranking.isEmpty {
                        Text("正在积累数据…")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(Array(ranking), id: \.mac) { item in
                                if let record = model.devices.first(where: { $0.device.mac.raw == item.mac }) {
                                    HStack(spacing: 10) {
                                        DeviceIcon(record: record)
                                        Text(record.displayName).font(.callout)
                                        Spacer()
                                        Text(Fmt.bytes(item.total.downloadBytes))
                                            .font(.callout.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("流量")
    }
}

/// Wi-Fi 页：双频电台状态 + 在线无线客户端。
struct WiFiView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card(title: "无线电台") {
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
                                        StatusDot(color: radio.enabled ? .green : .gray)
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

                Card(title: "无线客户端") {
                    let wireless = model.devices.filter { $0.device.isOnline && $0.device.connectionType != .wired }
                    if wireless.isEmpty {
                        Text("暂无无线客户端在线")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(wireless) { record in
                                HStack(spacing: 10) {
                                    DeviceIcon(record: record)
                                    Text(record.displayName).font(.callout)
                                    if let band = record.device.wifiBand {
                                        Text(band.rawValue)
                                            .font(.caption2)
                                            .padding(.horizontal, 5).padding(.vertical, 1)
                                            .background(.quaternary, in: Capsule())
                                    }
                                    Spacer()
                                    Text("↓\(Fmt.bps(record.device.downloadSpeed))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("Wi-Fi")
    }
}

/// 事件页。
struct AlertsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(model.events) { event in
            HStack(spacing: 10) {
                Image(systemName: event.icon)
                    .foregroundStyle(event.kind == .deviceOnline || event.kind == .wanUp ? Color.green : .orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(event.kind.rawValue) · \(event.deviceName)")
                        .font(.callout)
                    Text(event.at.formatted(.dateTime.month().day().hour().minute().second()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
        .overlay {
            if model.events.isEmpty {
                ContentUnavailableView("暂无事件", systemImage: "bell",
                                       description: Text("设备上下线、WAN 状态变化会出现在这里"))
            }
        }
        .navigationTitle("事件")
    }
}

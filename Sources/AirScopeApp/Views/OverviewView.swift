import SwiftUI
import Charts
import AirScopeKit

/// 概览页：网络状态 + 计数 + 流量趋势 + 活跃设备速览。
struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                connectionCard
                HStack(spacing: 16) {
                    Card(title: "设备") {
                        HStack(alignment: .firstTextBaseline, spacing: 18) {
                            StatTile(value: "\(model.onlineCount)", label: "在线", tint: .green)
                            StatTile(value: "\(model.offlineCount)", label: "离线", tint: .secondary)
                            Spacer()
                        }
                    }
                    Card(title: "实时流量 (WAN)") {
                        VStack(alignment: .leading, spacing: 6) {
                            SpeedPair(down: model.totalDown, up: model.totalUp)
                            Text("累计计数器此路由器不支持，图表为运行期观测")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Card(title: "下行趋势（最近 30 分钟）") {
                    wanChart
                        .frame(height: 160)
                }

                Card(title: "活跃设备") {
                    if model.topTrafficDevices.isEmpty {
                        Text("暂无在线设备")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 8)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(model.topTrafficDevices) { record in
                                HStack(spacing: 10) {
                                    DeviceIcon(record: record)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(record.displayName).font(.callout.weight(.medium))
                                        Text(record.device.ip ?? "—")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    SpeedPair(down: record.device.downloadSpeed, up: record.device.uploadSpeed)
                                        .font(.caption.monospacedDigit())
                                }
                            }
                        }
                    }
                }

                Card(title: "最近事件") {
                    if model.events.isEmpty {
                        Text("暂无事件")
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(model.events.prefix(5)) { event in
                                HStack(spacing: 8) {
                                    Image(systemName: event.icon)
                                        .foregroundStyle(event.kind == .deviceOnline || event.kind == .wanUp ? Color.green : .orange)
                                    Text(event.kind.rawValue + " · " + event.deviceName)
                                        .font(.callout)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(event.at.formatted(.dateTime.hour().minute().second()))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("概览")
    }

    private var connectionCard: some View {
        Card(title: "网络状态") {
            HStack(spacing: 12) {
                Image(systemName: model.status.wanConnected ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(model.status.wanConnected ? .green : .orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.connectionState.label)
                        .font(.title3.weight(.semibold))
                    if let info = model.routerInfo {
                        Text("\(info.vendor) \(info.model ?? "") · \(info.firmwareVersion ?? "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if case .failed(let msg) = model.connectionState {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let uptime = model.status.uptimeSeconds {
                        Text("路由器已运行 \(Duration.seconds(uptime).formatted(.units(width: .narrow)))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                if !model.status.wanConnected && !model.useMock {
                    Button("重连") { model.restart() }
                        .controlSize(.small)
                }
            }
        }
    }

    private var wanChart: some View {
        Chart(model.wanHistory.all, id: \.at) { p in
            AreaMark(x: .value("时间", p.at), y: .value("下行", p.downBps))
                .foregroundStyle(.blue.gradient.opacity(0.3))
                .interpolationMethod(.monotone)
            LineMark(x: .value("时间", p.at), y: .value("下行", p.downBps))
                .foregroundStyle(.blue)
                .interpolationMethod(.monotone)
            LineMark(x: .value("时间", p.at), y: .value("上行", p.upBps))
                .foregroundStyle(.green)
                .interpolationMethod(.monotone)
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(Fmt.bps(Int64(v)))
                            .font(.caption2)
                    }
                }
            }
        }
        .chartLegend(.hidden)
    }
}

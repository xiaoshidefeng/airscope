import SwiftUI
import Charts
import AirScopeKit

/// 概览页：网络状态 + 实时流量 hero + 趋势 + 活跃设备速览 + 最近事件。
/// 设备行与"查看全部"都是动线出口：点击直达设备详情 / 对应页面。
struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.gap) {
                connectionCard
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Theme.gap) {
                        devicesCard
                        trafficCard
                    }
                    VStack(spacing: Theme.gap) {
                        devicesCard
                        trafficCard
                    }
                }
                Card(title: trendTitle, icon: "chart.xyaxis.line") {
                    wanChart
                        .frame(height: 160)
                }
                activeDevicesCard
                recentEventsCard
            }
            .padding(Theme.pagePadding)
        }
        .navigationTitle("概览")
    }

    // MARK: 子区块

    private var connectionCard: some View {
        Card(title: "网络状态", icon: "gauge.with.needle") {
            HStack(spacing: 12) {
                Image(systemName: model.status.wanConnected ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(model.status.wanConnected ? Theme.online : .orange)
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
                    // 连不上时给到真实原因（超时/拒绝/密码错），不再只有笼统的"无法连接"
                    if let err = model.lastPollError, !model.connectionState.isLive {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                    if let uptime = model.status.uptimeSeconds {
                        Text("路由器已运行 \(Duration.seconds(uptime).formatted(.units(width: .narrow)))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                if let sync = model.lastSync {
                    Text("同步于 \(sync.formatted(.dateTime.hour().minute().second()))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                if !model.status.wanConnected && !model.useMock {
                    Button("重连") { model.restart() }
                        .controlSize(.small)
                }
            }
        }
    }

    private var devicesCard: some View {
        Card(title: "设备", icon: "laptopcomputer.and.iphone", trailing: { MoreLink(page: .devices) }) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                StatTile(value: "\(model.onlineCount)", label: "在线", tint: Theme.online)
                StatTile(value: "\(model.offlineCount)", label: "离线", tint: .secondary)
                StatTile(value: "\(guestCount)", label: "访客", tint: .orange)
                Spacer()
            }
        }
    }

    private var trafficCard: some View {
        Card(title: "实时流量 (WAN)", icon: "arrow.up.arrow.down", trailing: { MoreLink(page: .traffic) }) {
            VStack(alignment: .leading, spacing: 6) {
                SpeedPair(down: model.totalDown, up: model.totalUp)
                Text("累计计数器此路由器不支持，图表为运行期观测")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var activeDevicesCard: some View {
        Card(title: "活跃设备", icon: "dot.radiowaves.left.and.right", trailing: { MoreLink(page: .devices) }) {
            if model.topTrafficDevices.isEmpty {
                Text("暂无在线设备")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 4) {
                    ForEach(model.topTrafficDevices) { record in
                        ClickableRow(mac: record.id) {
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
    }

    private var recentEventsCard: some View {
        Card(title: "最近事件", icon: "bell", trailing: { MoreLink(page: .alerts) }) {
            if model.events.isEmpty {
                Text("暂无事件")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 2) {
                    ForEach(model.events.prefix(5)) { event in
                        eventRow(event)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func eventRow(_ event: AppEvent) -> some View {
        let row = HStack(spacing: 8) {
            Image(systemName: event.icon)
                .foregroundStyle(event.kind == .deviceOnline || event.kind == .wanUp ? Theme.online : .orange)
            Text(event.kind.label + " · " + event.deviceName)
                .font(.callout)
                .lineLimit(1)
            Spacer()
            Text(event.at.formatted(.dateTime.hour().minute().second()))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        if let mac = event.deviceMAC {
            ClickableRow(mac: mac) { row }
        } else {
            row
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
        }
    }

    private var guestCount: Int {
        model.devices.filter { $0.device.isOnline && $0.device.connectionType == .wifiGuest }.count
    }

    /// 标题如实反映缓冲区内的数据跨度（重启后从零积累，不谎称 30 分钟）。
    private var trendTitle: String {
        let points = model.wanHistory.all
        guard let first = points.first?.at else { return "下行趋势" }
        let minutes = Int(Date().timeIntervalSince(first) / 60)
        if minutes >= 1 { return "下行趋势（最近 \(minutes) 分钟）" }
        return "下行趋势（数据积累中，\(points.count) 个采样点）"
    }

    private var wanChart: some View {
        Chart(model.wanHistory.all, id: \.at) { p in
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
                        Text(Fmt.bps(v))
                            .font(.caption2)
                    }
                }
            }
        }
        .chartLegend(.hidden)
    }
}

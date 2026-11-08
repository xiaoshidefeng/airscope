import SwiftUI
import Charts
import AirScopeKit

/// 菜单栏弹出面板（参考 Stats/Current 的紧凑信息密度）。
struct MenuPopover: View {
    @Bindable var model: AppModel
    let openMain: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            // 头部：连接状态
            HStack {
                StatusDot(color: model.connectionState.isLive ? .green : .orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.routerInfo?.model ?? "AirScope")
                        .font(.callout.weight(.semibold))
                    Text(model.connectionState.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(Fmt.relative(model.lastSync))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Divider()

            // 设备计数 + 速率
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(model.onlineCount)")
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                    Text("在线设备")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    SpeedPair(down: model.totalDown, up: model.totalUp)
                    if model.offlineCount > 0 {
                        Text("\(model.offlineCount) 台离线")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // 迷你趋势图（最近 5 分钟 WAN 下行）
            if model.wanHistory.all.count > 2 {
                Chart(model.wanHistory.all.suffix(100), id: \.at) { p in
                    AreaMark(
                        x: .value("时间", p.at),
                        y: .value("下行", p.downBps)
                    )
                    .foregroundStyle(.blue.gradient.opacity(0.35))
                    .interpolationMethod(.monotone)
                    LineMark(
                        x: .value("时间", p.at),
                        y: .value("下行", p.downBps)
                    )
                    .foregroundStyle(.blue)
                    .interpolationMethod(.monotone)
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 44)
            }

            Divider()

            // 活跃设备（按下行排序）
            VStack(spacing: 6) {
                ForEach(model.topTrafficDevices) { record in
                    HStack(spacing: 8) {
                        DeviceIcon(record: record)
                            .font(.body)
                            .frame(width: 22)
                        Text(record.displayName)
                            .font(.callout)
                            .lineLimit(1)
                        Spacer()
                        Text("↓\(Fmt.bps(record.device.downloadSpeed))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            HStack {
                Button("打开 AirScope", action: openMain)
                    .buttonStyle(.borderless)
                Spacer()
                Button("设置") {
                    openMain()
                    // Settings 窗口由应用菜单打开；此处打开主窗口兜底
                }
                .buttonStyle(.borderless)
            }
            .font(.callout)
        }
        .padding(12)
        .frame(width: 300)
        .task { model.start() }
    }
}

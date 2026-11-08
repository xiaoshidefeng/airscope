import SwiftUI
import AppKit
import Charts
import AirScopeKit

/// 菜单栏弹出面板（参考 Stats/Current 的紧凑信息密度）。
/// 活跃设备行可点击：直接打开主窗口并下钻到该设备详情。
struct MenuPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettingsAction

    /// LSUIElement 应用常驻后台：先激活 App 再开窗口，否则窗口会创建在
    /// 其他应用后面，看起来像"点了没反应"。
    private func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if let win = NSApp.windows.first(where: {
                ($0.identifier?.rawValue.contains("main") ?? false) || $0.title == "AirScope"
            }), !win.isVisible {
                win.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// 打开设置。SettingsLink 在 LSUIElement 下存在"开了但在别的应用后面"
    /// 的问题（偶发像"没反应"）；NSApp.sendAction(showSettingsWindow:) 在
    /// macOS 15 的 SwiftUI Settings 场景下又根本不开窗。正解是 macOS 14+
    /// 的 openSettings 环境动作，配 activate + 兜底置前（与主窗口同一套）。
    private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        openSettingsAction()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            NSApp.activate(ignoringOtherApps: true)
            if let win = NSApp.windows.first(where: {
                $0.title == "设置"
                    || $0.identifier?.rawValue.lowercased().contains("settings") == true
            }) {
                win.makeKeyAndOrderFront(nil)
            }
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            Divider()
            summaryRow

            // 迷你趋势图（最近 5 分钟 WAN 下行）
            if model.wanHistory.all.count > 2 {
                Chart(model.wanHistory.all.suffix(100), id: \.at) { p in
                    AreaMark(
                        x: .value("时间", p.at),
                        y: .value("下行", p.downBps)
                    )
                    .foregroundStyle(Theme.down.gradient.opacity(0.35))
                    .interpolationMethod(.monotone)
                    LineMark(
                        x: .value("时间", p.at),
                        y: .value("下行", p.downBps)
                    )
                    .foregroundStyle(Theme.down)
                    .interpolationMethod(.monotone)
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 44)
            }

            Divider()

            // 活跃设备（按下行排序）；点击 → 主窗口设备详情
            VStack(spacing: 2) {
                ForEach(model.topTrafficDevices) { record in
                    Button {
                        model.openDevice(record.id)
                        openMainWindow()
                    } label: {
                        HStack(spacing: 8) {
                            DeviceIcon(record: record)
                                .font(.body)
                                .frame(width: 22)
                            Text(record.displayName)
                                .font(.callout)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            Text("↓\(Fmt.bps(record.device.downloadSpeed))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Theme.down.opacity(0.85))
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            HStack {
                Button(action: openMainWindow) {
                    Text("打开 AirScope")
                }
                .buttonStyle(.borderless)
                Spacer()
                Button(action: openSettings) {
                    Text("设置")
                }
                .buttonStyle(.borderless)
                // 常驻菜单栏应用必须有可发现的退出入口
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Label("退出", systemImage: "power")
                        .labelStyle(.titleOnly)
                }
                .buttonStyle(.borderless)
            }
            .font(.callout)
        }
        .padding(12)
        .frame(width: 300)
        // 关键：MenuBarExtra 的菜单材质在深色菜单栏下会显得过暗且与前景解析不一致，
        // 铺一层跟随系统外观的不透明底色保证文字对比度。
        .background(Color(nsColor: .windowBackgroundColor))
        .task { model.start() }
    }

    // MARK: 子区块

    private var header: some View {
        HStack {
            StatusDot(color: model.connectionState.isLive ? Theme.online : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.routerInfo?.model ?? "AirScope")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(model.connectionState.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let sync = model.lastSync {
                Text(sync.formatted(.dateTime.hour().minute().second()))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private var summaryRow: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(model.onlineCount)")
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("在线设备")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                SpeedPair(down: model.totalDown, up: model.totalUp)
                if model.offlineCount > 0 {
                    Text("\(model.offlineCount) 台离线")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

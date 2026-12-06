import SwiftUI
import AppKit
import AirScopeKit

/// 主窗口骨架：品牌头部 + 侧栏导航 + 详情区。
/// 页面与设备选中态都存在共享 AppModel 上，任何入口（事件、概览、
/// 流量排行、Wi-Fi、菜单栏）都能直接把主窗口带到对应位置。
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettingsAction

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            VStack(spacing: 0) {
                BrandHeader()
                List(selection: $model.page) {
                    Section {
                        ForEach([AppPage.overview, .devices, .traffic, .wifi, .alerts, .diagnostics]) { page in
                            NavigationLink(value: page) {
                                Label(page.label, systemImage: page.symbol)
                            }
                            .badge(badgeText(for: page))
                        }
                    }
                    Section {
                        // 设置统一走独立 Settings 窗口（带窗口尺寸/生命周期），不在详情区内嵌
                        Button {
                            openSettingsWindow(openSettingsAction)
                        } label: {
                            Label("设置", systemImage: "gearshape")
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listStyle(.sidebar)
                // 保底宽度：品牌头（logo + 名称 + 状态）需要 ~150pt，太窄会挤压换行
                .navigationSplitViewColumnWidth(min: 175, ideal: 205, max: 280)
            }
        } detail: {
            switch model.page ?? .overview {
            case .overview: OverviewView()
            case .devices: DevicesView()
            case .traffic: TrafficView()
            case .wifi: WiFiView()
            case .alerts: AlertsView()
            case .diagnostics: DiagnosticsView()
            }
        }
        .task {
            model.start()
            await openSettingsDevCheckIfNeeded()
        }
    }

    /// 开发便利（UI 验收）：`-openSettings` 用 openSettings 环境动作打开设置，
    /// 把窗口列表打到日志后退出（验证设置窗口确实出现）。
    private func openSettingsDevCheckIfNeeded() async {
        guard CommandLine.arguments.contains("-openSettings") else { return }
        try? await Task.sleep(for: .seconds(4))
        NSApp.activate(ignoringOtherApps: true)
        openSettingsAction()
        try? await Task.sleep(for: .seconds(2))
        let titles = NSApp.windows.map { "\($0.title)|visible=\($0.isVisible)" }
        NSLog("AirScope: windows after openSettings → \(titles)")
        exit(0)
    }

    /// 侧栏徽标：受管模式设备页显示在线数；非受管模式概览页待认证时提示；事件页显示记录数。
    private func badgeText(for page: AppPage) -> Text? {
        switch page {
        case .overview where model.isUnmanagedMode && model.effectiveCaptiveState.needsLogin:
            Text("认证")
        case .devices where !model.isUnmanagedMode && model.onlineCount > 0:
            Text("\(model.onlineCount)")
        case .alerts where !model.events.isEmpty:
            Text("\(model.events.count)")
        default: nil
        }
    }
}

/// 侧栏顶部品牌头：logo + 应用名 + 实时模式/连接状态。
/// 菜单栏应用的主窗口是唯一"门面"，把状态常驻在导航上方，
/// 任何页面都能一眼确认当前是家庭受管路由器还是外出公共/本机观测模式。
struct BrandHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            BrandMark(size: 34)

            VStack(alignment: .leading, spacing: 1) {
                Text("AirScope")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                HStack(spacing: 4) {
                    StatusDot(color: model.statusSummaryTint)
                    // 侧栏可以拖得很窄：用短状态并允许折成两行，别把句子截成"本机…"
                    Text(model.statusSummaryShortLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }
}

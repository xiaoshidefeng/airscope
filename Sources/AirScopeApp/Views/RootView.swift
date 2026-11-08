import SwiftUI
import AirScopeKit

/// 主窗口骨架：侧栏导航 + 详情区。
/// 页面与设备选中态都存在共享 AppModel 上，任何入口（事件、概览、
/// 流量排行、Wi-Fi、菜单栏）都能直接把主窗口带到对应位置。
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettingsAction

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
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
                        NSApp.activate(ignoringOtherApps: true)
                        openSettingsAction()
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("AirScope")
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

    /// 侧栏徽标：设备页显示在线数，事件页显示未读事件量；nil = 不显示。
    private func badgeText(for page: AppPage) -> Text? {
        switch page {
        case .devices where model.onlineCount > 0: Text("\(model.onlineCount)")
        case .alerts where !model.events.isEmpty: Text("\(model.events.count)")
        default: nil
        }
    }
}

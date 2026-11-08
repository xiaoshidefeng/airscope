import SwiftUI
import AirScopeKit

/// 主窗口骨架：侧栏导航 + 详情区。
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Page = .overview

    enum Page: String, Hashable {
        case overview, devices, traffic, wifi, alerts, settings
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                NavigationLink(value: Page.overview) { Label("概览", systemImage: "gauge.with.needle") }
                NavigationLink(value: Page.devices) { Label("设备", systemImage: "laptopcomputer.and.iphone") }
                    .badge(model.onlineCount)
                NavigationLink(value: Page.traffic) { Label("流量", systemImage: "chart.xyaxis.line") }
                NavigationLink(value: Page.wifi) { Label("Wi-Fi", systemImage: "wifi") }
                NavigationLink(value: Page.alerts) { Label("事件", systemImage: "bell") }
                    .badge(model.events.count)
                Divider()
                NavigationLink(value: Page.settings) { Label("设置", systemImage: "gearshape") }
            }
            .listStyle(.sidebar)
            .navigationTitle("AirScope")
        } detail: {
            switch selection {
            case .overview: OverviewView()
            case .devices: DevicesView()
            case .traffic: TrafficView()
            case .wifi: WiFiView()
            case .alerts: AlertsView()
            case .settings: SettingsView()
            }
        }
        .task { model.start() }
    }
}

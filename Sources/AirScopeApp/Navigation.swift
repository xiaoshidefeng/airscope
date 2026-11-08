import SwiftUI

/// 主窗口页面。放公共位置，供 AppModel（导航状态）、RootView（侧栏）、
/// 各页面与菜单栏（下钻入口）统一引用。
enum AppPage: String, Hashable, CaseIterable, Identifiable {
    // settings 不在此列：设置统一走独立 Settings 窗口（RootView 侧栏按钮 /
    // MenuPopover 按钮都唤起 Settings scene），避免同一表单两处呈现、两份状态。
    case overview, devices, traffic, wifi, alerts, diagnostics

    var id: String { rawValue }

    var label: String {
        switch self {
        case .overview: "概览"
        case .devices: "设备"
        case .traffic: "流量"
        case .wifi: "Wi-Fi"
        case .alerts: "事件"
        case .diagnostics: "诊断"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.needle"
        case .devices: "laptopcomputer.and.iphone"
        case .traffic: "chart.xyaxis.line"
        case .wifi: "wifi"
        case .alerts: "bell"
        case .diagnostics: "stethoscope"
        }
    }
}

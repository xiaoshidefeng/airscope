import SwiftUI

/// 主窗口页面。放公共位置，供 AppModel（导航状态）、RootView（侧栏）、
/// 各页面与菜单栏（下钻入口）统一引用。
enum AppPage: String, Hashable, CaseIterable, Identifiable {
    case overview, devices, traffic, wifi, alerts, diagnostics, settings

    var id: String { rawValue }

    var label: String {
        switch self {
        case .overview: "概览"
        case .devices: "设备"
        case .traffic: "流量"
        case .wifi: "Wi-Fi"
        case .alerts: "事件"
        case .diagnostics: "诊断"
        case .settings: "设置"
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
        case .settings: "gearshape"
        }
    }
}

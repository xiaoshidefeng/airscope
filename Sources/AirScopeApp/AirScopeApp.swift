import SwiftUI
import AppKit
import AirScopeKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_: Notification) {
        // 开发便利：`open AirScope.app --args -seedPassword <pwd>` 用 App 自身身份
        // 把密码写入 Keychain（ACL 归属本 App，避免跨二进制读取被拦）。
        if let args = CommandLine.arguments.firstIndex(of: "-seedPassword"),
           args + 1 < CommandLine.arguments.count {
            let pwd = CommandLine.arguments[args + 1]
            try? KeychainStore.save(password: pwd)
            NSLog("AirScope: password seeded into Keychain by app itself")
        }
        // LSUIElement（纯菜单栏）下 SwiftUI 不会自动呈现 WindowGroup；
        // 首启动把主窗口调到前台，用户关闭后仅保留菜单栏。
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.contentViewController != nil }) {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            DispatchQueue.main.async {
                if let window = NSApp.windows.first(where: { $0.contentViewController != nil }) {
                    window.makeKeyAndOrderFront(nil)
                }
            }
        }
        return true
    }
}

@main
struct AirScopeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared
    @Environment(\.openWindow) private var openWindow

    init() {
        // 菜单栏常驻意味着 App 一启动就要轮询，不依赖任何窗口打开
        Task { @MainActor in AppModel.shared.start() }
    }

    var body: some Scene {
        // 主窗口
        WindowGroup("AirScope", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 880, minHeight: 560)
        }
        .defaultSize(width: 1040, height: 660)

        // 菜单栏常驻
        MenuBarExtra {
            MenuPopover(model: model, openMain: { openWindow(id: "main") })
                .environment(model)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: model.connectionState.isLive ? "wifi" : "wifi.slash")
                Text("\(model.onlineCount)")
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
                .frame(width: 460)
        }
    }
}

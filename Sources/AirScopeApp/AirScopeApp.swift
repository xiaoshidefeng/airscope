import SwiftUI
import AppKit
import CoreGraphics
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
        // 开发便利（UI 验收）：`-snapshot <path>` 等数据积累后把主窗口内容
        // 渲染为 PNG 并退出。AppKit cacheDisplay 只读自己的视图层级，
        // 不触发 macOS 屏幕录制权限。
        if let i = CommandLine.arguments.firstIndex(of: "-snapshot"),
           i + 1 < CommandLine.arguments.count {
            let path = CommandLine.arguments[i + 1]
            // 拉高窗口再截，让整页滚动内容都进入视口（仅 -snapshot 开发路径）
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                if let win = NSApp.windows.first(where: { $0.contentViewController != nil }) {
                    var frame = win.frame
                    frame.origin.y -= 1500
                    frame.size.height += 1500
                    win.setFrame(frame, display: true)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.5) {
                // 优先 CGWindowListCreateImage（合成真实屏显，含懒加载单元格）；
                // 仅允许截自己的窗口，不触发屏幕录制权限。
                if let win = NSApp.windows.first(where: { $0.contentViewController != nil }),
                   let cg = CGWindowListCreateImage(.null, .optionIncludingWindow,
                                                    CGWindowID(win.windowNumber), [.bestResolution]) {
                    let rep = NSBitmapImageRep(cgImage: cg)
                    if !AppDelegate.isBlank(rep),
                       let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: path))
                        NSLog("AirScope: snapshot(cg) written to \(path)")
                        exit(0)
                    }
                    // 显示器休眠 / 窗口不在当前空间时截到的是纯黑图：退回离屏渲染
                    NSLog("AirScope: snapshot(cg) is blank → fallback to cacheDisplay")
                }
                guard let win = NSApp.windows.first(where: { $0.contentViewController != nil }),
                      let content = win.contentView,
                      let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { exit(2) }
                content.cacheDisplay(in: content.bounds, to: rep)
                guard let png = rep.representation(using: .png, properties: [:]) else { exit(3) }
                try? png.write(to: URL(fileURLWithPath: path))
                NSLog("AirScope: snapshot written to \(path)")
                exit(0)
            }
        }
        // 开发便利（UI 验收）：`-snapshotPopover <path>` 把菜单栏弹出面板的内容
        // 渲染到离屏 NSPanel 截为 PNG（MenuBarExtra 无法用公开 API 程序化打开）。
        if let i = CommandLine.arguments.firstIndex(of: "-snapshotPopover"),
           i + 1 < CommandLine.arguments.count {
            let path = CommandLine.arguments[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                let host = NSHostingView(rootView: MenuPopover().environment(AppModel.shared))
                host.frame = NSRect(x: 0, y: 0, width: 320, height: 500)
                host.frame.size = host.fittingSize
                let panel = NSPanel(contentRect: host.frame,
                                    styleMask: [.borderless, .titled], backing: .buffered, defer: false)
                panel.contentView = host
                panel.makeKeyAndOrderFront(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(2) }
                    host.cacheDisplay(in: host.bounds, to: rep)
                    guard let png = rep.representation(using: .png, properties: [:]) else { exit(3) }
                    try? png.write(to: URL(fileURLWithPath: path))
                    NSLog("AirScope: popover snapshot written to \(path)")
                    exit(0)
                }
            }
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

    /// 纯黑判定（稀疏采样）：显示器休眠或窗口不在当前空间时，按窗口 ID 截屏得到的是全黑图。
    private static func isBlank(_ rep: NSBitmapImageRep) -> Bool {
        let step = max(1, min(rep.pixelsWide, rep.pixelsHigh) / 24)
        var y = 0
        while y < rep.pixelsHigh {
            var x = 0
            while x < rep.pixelsWide {
                if let c = rep.colorAt(x: x, y: y), c.brightnessComponent > 0.02 { return false }
                x += step
            }
            y += step
        }
        return true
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

    /// 退出前停掉轮询/探测，让在途的 SQLite 写自然收尾。
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        AppModel.shared.stop()
        return .terminateNow
    }
}

@main
struct AirScopeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    init() {
        // 菜单栏常驻意味着 App 一启动就要轮询，不依赖任何窗口打开
        Task { @MainActor in AppModel.shared.start() }
    }

    var body: some Scene {
        // 主窗口：单实例 Window 场景。WindowGroup 允许多窗口，
        // 菜单栏反复点"打开 AirScope"会叠出多个窗口；Window 保证
        // openWindow(id:) 永远聚焦唯一主窗口。
        Window("AirScope", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 880, minHeight: 560)
        }
        .defaultSize(width: 1040, height: 660)

        // 菜单栏常驻
        MenuBarExtra {
            MenuPopover()
                .environment(model)
        } label: {
            HStack(spacing: 3) {
                if model.showsMenuBarTrafficArrows {
                    MenuBarTrafficArrows()
                }
                if model.showsMenuBarStatusSymbol {
                    Image(systemName: model.menuBarSymbol)
                }
                if !model.menuBarLabel.isEmpty {
                    Text(model.menuBarLabel)
                        .monospacedDigit()
                }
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

import SwiftUI
import ServiceManagement
import AirScopeKit

/// 设置页：监控模式（受管/自动/本机观测）+ 路由器连接（密码入 Keychain）+ 轮询 + 通用/开发选项。
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    @AppStorage("routerHost") private var routerHost = "192.168.1.1"
    @AppStorage("pollInterval") private var pollInterval = 3.0
    @AppStorage("useMock") private var useMock = false
    @AppStorage("monitoringMode") private var monitoringModeRaw = MonitoringModePreference.auto.rawValue
    @AppStorage("enableCaptiveProbe") private var enableCaptiveProbe = true
    @AppStorage("menuBarTrafficStyle") private var menuBarTrafficStyle = MenuBarTrafficStyle.devices.rawValue

    @State private var password = ""
    // Keychain 读取绝不能在视图初始化期同步做：ACL 不信任当前二进制时
    // 会等待用户授权 UI，LSUIElement 启动期没有 UI → 主线程死锁（启动卡死）。
    @State private var hasStoredPassword = false
    @State private var statusMessage: String?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    private var selectedMode: MonitoringModePreference {
        MonitoringModePreference(rawValue: monitoringModeRaw) ?? .auto
    }

    private var selectedTrafficStyle: MenuBarTrafficStyle {
        MenuBarTrafficStyle(rawValue: menuBarTrafficStyle) ?? .devices
    }

    var body: some View {
        Form {
            Section("监控模式") {
                Picker("工作模式", selection: $monitoringModeRaw) {
                    ForEach(MonitoringModePreference.allCases) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }
                Text(selectedMode.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("非受管网络下检测外网与网页认证", isOn: $enableCaptiveProbe)
                Text("仅访问 Apple 标准认证探测地址（captive.apple.com）及当前网络 DHCP 下发的门户接口，用于判断是否需要网页登录，零遥测、不上传数据；关闭后仅读取系统本地状态。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Section("受管路由器（TP-Link）") {
                LabeledContent {
                    HStack {
                        // 注意：Form 会把 TextField 的 prompt 提升为额外行标签，
                        // 这里必须留空，否则值会被渲染两遍
                        TextField("", text: $routerHost)
                            .textFieldStyle(.roundedBorder)
                        StatusDot(color: model.statusSummaryTint)
                        Text(model.statusSummaryLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    Text("管理地址")
                }

                LabeledContent {
                    HStack {
                        SecureField("", text: $password)
                            .textFieldStyle(.roundedBorder)
                        if hasStoredPassword {
                            Button("清除已存密码") {
                                KeychainStore.delete()
                                hasStoredPassword = false
                                statusMessage = "已从钥匙串删除保存的密码"
                            }
                        }
                    }
                } label: {
                    Text("管理密码")
                }

                // 密码是否已设置用独立状态行说明，不藏在输入框占位符里
                LabeledContent("密码状态") {
                    if hasStoredPassword {
                        Label("已保存在 macOS 钥匙串，连接时自动使用",
                              systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(Theme.online)
                    } else if model.useMock {
                        Label("Mock 模式无需密码", systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(Theme.online)
                    } else if selectedMode == .localOnly {
                        Label("仅本机观测模式无需路由器密码", systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(Theme.online)
                    } else {
                        Label("未设置——在上方输入密码后点“保存并应用”",
                              systemImage: "exclamationmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                }

                Text("密码只存入 macOS Keychain，不写入任何文件或日志。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                if let info = model.routerInfo, !model.isUnmanagedMode {
                    LabeledContent("当前路由器") {
                        Text("\(info.vendor) \(info.model ?? "") (\(info.firmwareVersion ?? ""))")
                            .font(.callout)
                    }
                }
            }

            Section("轮询") {
                Picker("刷新间隔", selection: $pollInterval) {
                    Text("2 秒（最快）").tag(2.0)
                    Text("3 秒").tag(3.0)
                    Text("5 秒").tag(5.0)
                    Text("10 秒").tag(10.0)
                }
                // 受管模式看路由器的同步时间（降级期间本机观测也会刷新 lastSync）；跨天要带日期
                Text("上次同步：\((model.isUnmanagedMode ? model.lastSync : model.lastRouterSync).map(Fmt.syncStamp) ?? "—")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("菜单栏") {
                Picker("流量显示", selection: $menuBarTrafficStyle) {
                    ForEach(MenuBarTrafficStyle.allCases) { style in
                        Text(style.label).tag(style.rawValue)
                    }
                }
                Text(selectedTrafficStyle.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("通用") {
                Toggle("登录时启动 AirScope", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            // 注册失败（如 swift run 的裸二进制无 bundle）回弹到真实状态
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                            statusMessage = "开机自启设置失败：\(error.localizedDescription)"
                        }
                    }
            }

            Section("开发者") {
                Toggle("使用 Mock 数据源（不连真实路由器）", isOn: $useMock)
            }

            Section {
                HStack {
                    Button("保存并应用") {
                        if !password.isEmpty {
                            do {
                                try KeychainStore.save(password: password)
                                hasStoredPassword = true
                                statusMessage = "密码已存入 Keychain"
                                password = ""
                            } catch {
                                statusMessage = "Keychain 写入失败：\(error)"
                            }
                        }
                        UserDefaults.standard.set(routerHost, forKey: "routerHost")
                        UserDefaults.standard.set(pollInterval, forKey: "pollInterval")
                        UserDefaults.standard.set(useMock, forKey: "useMock")
                        UserDefaults.standard.set(monitoringModeRaw, forKey: "monitoringMode")
                        UserDefaults.standard.set(enableCaptiveProbe, forKey: "enableCaptiveProbe")
                        model.useMock = useMock
                        model.pollInterval = pollInterval
                        model.modePreference = selectedMode
                        model.enableCaptiveProbe = enableCaptiveProbe
                        model.menuBarTrafficStyle = selectedTrafficStyle
                        model.restart()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedMode == .managed && !useMock && !hasStoredPassword && password.isEmpty)

                    if let msg = statusMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("设置")
        .task { hasStoredPassword = KeychainStore.load() != nil }
    }
}

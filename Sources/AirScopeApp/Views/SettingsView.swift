import SwiftUI
import AirScopeKit

/// 设置页：路由器连接（密码入 Keychain）+ 轮询 + 数据源。
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    @AppStorage("routerHost") private var routerHost = "192.168.1.1"
    @AppStorage("pollInterval") private var pollInterval = 3.0
    @AppStorage("useMock") private var useMock = false

    @State private var password = ""
    @State private var hasStoredPassword = KeychainStore.load() != nil
    @State private var statusMessage: String?

    var body: some View {
        Form {
            Section("路由器") {
                HStack {
                    TextField("管理地址", text: $routerHost)
                        .textFieldStyle(.roundedBorder)
                    StatusDot(color: model.connectionState.isLive ? .green : .orange)
                    Text(model.connectionState.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    SecureField(hasStoredPassword ? "已存储（输入可更换）" : "管理员密码", text: $password)
                        .textFieldStyle(.roundedBorder)
                    if hasStoredPassword {
                        Button("清除") {
                            KeychainStore.delete()
                            hasStoredPassword = false
                            statusMessage = "Keychain 密码已删除"
                        }
                    }
                }
                Text("密码只存入 macOS Keychain，不写入任何文件或日志。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                if let info = model.routerInfo {
                    LabeledContent("已连接设备") {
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
                Text("上次同步：\(model.lastSync.map { $0.formatted(.dateTime.hour().minute().second()) } ?? "—")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("开发者") {
                Toggle("使用 Mock 数据源（不连真实路由器）", isOn: $useMock)
            }

            Section {
                HStack {
                    Button("保存并重连") {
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
                        model.useMock = useMock
                        model.pollInterval = pollInterval
                        model.restart()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.useMock && !hasStoredPassword && password.isEmpty)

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
    }
}

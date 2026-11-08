import Foundation
import AirScopeKit

/// AirScope 调试探针：对真实路由器做只读端到端验证。
///
/// 密码来源（按优先级）：
/// 1. macOS Keychain（服务 com.airscope.app）
/// 2. 环境变量 AIRSCOPE_ROUTER_PASSWORD
///
/// 用法：
///   airscope-probe login              验证认证
///   airscope-probe info               路由器信息
///   airscope-probe devices            在线设备一次性列表
///   airscope-probe all                含离线的全部已知设备
///   airscope-probe wifi               双频无线信息
///   airscope-probe watch [间隔秒]     持续轮询（默认 3s）
///   airscope-probe verify             全端点验证（里程碑 0 清单）
///   airscope-probe keychain-set       从环境变量写入 Keychain
@main
struct Probe {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        let host = ProcessInfo.processInfo.environment["AIRSCOPE_ROUTER_HOST"] ?? "192.168.1.1"
        guard let command = args.first else { usage(); exit(2) }

        do {
            switch command {
            case "keychain-set":
                guard let pwd = ProcessInfo.processInfo.environment["AIRSCOPE_ROUTER_PASSWORD"], !pwd.isEmpty else {
                    print("❌ 未设置 AIRSCOPE_ROUTER_PASSWORD 环境变量"); exit(1)
                }
                try KeychainStore.save(password: pwd)
                print("✅ 密码已写入 Keychain（永不写入文件/日志）")

            case "keychain-clear":
                KeychainStore.delete()
                print("✅ Keychain 密码已删除")

            default:
                let adapter = try TPLinkAdapter(host: host, passwordProvider: { () -> String in
                    if let k = KeychainStore.load() { return k }
                    if let e = ProcessInfo.processInfo.environment["AIRSCOPE_ROUTER_PASSWORD"] { return e }
                    print("❌ 无密码：先 `keychain-set` 或设 AIRSCOPE_ROUTER_PASSWORD")
                    exit(1)
                })
                try await run(command, adapter: adapter, args: args)
            }
        } catch let error as TPError {
            print("❌ TPError: \(error)")
            exit(1)
        } catch {
            print("❌ \(error)")
            exit(1)
        }
    }

    static func run(_ command: String, adapter: TPLinkAdapter, args: [String], host0: String = "192.168.1.1") async throws {
        switch command {
        case "login":
            let info = try await adapter.connect()
            print("✅ 登录成功：\(info.vendor) \(info.model ?? "?") hw=\(info.hardwareVersion ?? "?") fw=\(info.firmwareVersion ?? "?")")

        case "info":
            let info = try await adapter.connect()
            print("型号: \(info.model ?? "?")")
            print("硬件: \(info.hardwareVersion ?? "?")")
            print("固件: \(info.firmwareVersion ?? "?")")

        case "devices":
            _ = try await adapter.connect()
            let devices = try await adapter.fetchOnlineDevices()
            printTable(devices)

        case "all":
            _ = try await adapter.connect()
            let devices = try await adapter.fetchAllKnownDevices()
            printTable(devices)

        case "wifi":
            _ = try await adapter.connect()
            let status = try await adapter.fetchRouterStatus()
            guard let wifi = status.wifi else { print("（无 WiFi 信息）"); return }
            if let ssid = wifi.unifiedSSID { print("易展统一 SSID: \(ssid)") }
            for r in wifi.radios {
                let ch = (r.channel ?? 0) == 0 ? "auto" : "\(r.channel!)"
                print("\(r.band.rawValue): \(r.enabled ? "开启" : "关闭")  SSID=\(r.ssid ?? "?")  信道=\(ch)")
            }

        case "watch":
            let interval = Double(args.count > 1 ? args[1] : "") ?? 3.0
            _ = try await adapter.connect()
            print("持续轮询（每 \(interval)s，Ctrl-C 退出）… 单位注记：设备速率=B/s，WAN 已归一为 B/s")
            var lastWanCheck = Date.distantPast
            while true {
                let start = Date()
                do {
                    let (devices, status) = try await adapter.fetchSnapshot()
                    print("── \(start.formatted(.dateTime.hour().minute().second()))  在线 \(devices.count) 台")
                    for d in devices.sorted(by: { ($0.downloadSpeed ?? -1) > ($1.downloadSpeed ?? -1) }) {
                        let name = d.hostname?.nonEmpty ?? (d.isCurrentHost ? "本机(随机MAC)" : "匿名")
                        let band = d.wifiBand.map { "\($0.rawValue)" } ?? "有线"
                        print("   \(d.ip ?? "?")  \(name)  [\(band)] ↓\(fmtBps(d.downloadSpeed)) ↑\(fmtBps(d.uploadSpeed))")
                    }
                    print("   WAN ↓\(fmtBps(status.wanDownloadBps)) ↑\(fmtBps(status.wanUploadBps))  (连接: \(status.wanConnected ? "✓" : "✗"))")
                    // 每 60 秒核对一次 WAN 与设备合计的单位关系（api-catalog 注记的持续复核）
                    if start.timeIntervalSince(lastWanCheck) > 60 {
                        let sum = devices.reduce(Int64(0)) { $0 + ($1.downloadSpeed ?? 0) }
                        print("   [单位复核] 设备合计 ↓=\(fmtBps(sum)) vs WAN ↓=\(fmtBps(status.wanDownloadBps))")
                        lastWanCheck = start
                    }
                } catch {
                    print("   ⚠️ 本轮失败: \(error)（重试中）")
                }
                let sleep = max(0.5, interval - Date().timeIntervalSince(start))
                try await Task.sleep(for: .seconds(sleep))
            }

        case "verify":
            try await verify(adapter)

        case "dsdebug":
            // 复刻 fetchAllHosts 的请求体，打印原始响应与解码结果
            let client = try TPClient(host: host0, passwordProvider: { KeychainStore.load() ?? (ProcessInfo.processInfo.environment["AIRSCOPE_ROUTER_PASSWORD"] ?? "") })
            try await client.login()
            let body: [String: Any] = [
                "method": "get",
                "hosts_info": ["table": "host_info", "name": "cap_host_num"],
                "network": ["name": "iface_mac"],
                "hyfi": ["table": ["connected_ext"]],
            ]
            let raw = try await client.debugPost(body)
            print("RAW response (\(raw.count) bytes):")
            print(raw.prefix(600))
            let all = try await client.fetchAllHosts()
            print("\nfetchAllHosts decoded: \(all.count) 台")

        default:
            usage(); exit(2)
        }
    }

    static func verify(_ adapter: TPLinkAdapter) async throws {
        var pass = 0, fail = 0
        func check(_ name: String, _ cond: Bool, detail: String = "") {
            if cond { pass += 1; print("  ✅ \(name) \(detail)") }
            else { fail += 1; print("  ❌ \(name) \(detail)") }
        }
        print("== 里程碑 0 验证清单 ==")
        let info = try await adapter.connect()
        check("B1 device_info", true, detail: "→ \(info.model ?? "?") / \(info.firmwareVersion ?? "?")")

        let (online, status) = try await adapter.fetchSnapshot()
        check("C1 online_host", !online.isEmpty, detail: "→ \(online.count) 台在线")
        check("B2 wan_status", status.wanIP != nil, detail: "→ \(status.wanIP ?? "?") proto=\(status.wanProto ?? "?")")
        check("设备实时速率", online.contains { ($0.downloadSpeed ?? 0) > 0 || ($0.uploadSpeed ?? 0) > 0 })
        check("频段字段", online.contains { $0.wifiBand != nil })

        let all = try await adapter.fetchAllKnownDevices()
        check("C2 host_info(含离线)", all.count >= online.count, detail: "→ 共 \(all.count) 台")
        check("能力标记", adapter.capabilities.perDeviceTraffic)

        let status2 = try await adapter.fetchRouterStatus()
        let radioDetail = status2.wifi?.radios.map { "\($0.band.rawValue) ch=\($0.channel ?? 0)" }.joined(separator: ", ") ?? ""
        check("D1 wireless", !(status2.wifi?.radios.isEmpty ?? true), detail: radioDetail)
        print("== 结果：\(pass) 通过 / \(fail) 失败 ==")
        if fail > 0 { exit(1) }
    }

    static func printTable(_ devices: [NetworkDevice]) {
        for d in devices.sorted(by: { ($0.downloadSpeed ?? -1) > ($1.downloadSpeed ?? -1) }) {
            let name = d.hostname?.nonEmpty ?? (d.isCurrentHost ? "本机(随机MAC)" : "匿名")
            let band = d.wifiBand.map { "\($0.rawValue)" } ?? (d.connectionType == .wired ? "有线" : "?")
            let flag = d.isCurrentHost ? " ←本机" : ""
            print("\(d.ip ?? "?")\t\(name)\t[\(band)]\t↓\(fmtBps(d.downloadSpeed))\t↑\(fmtBps(d.uploadSpeed))\t\(d.mac.display)\(flag)")
        }
        print("共 \(devices.count) 台")
    }

    static func fmtBps(_ bps: Int64?) -> String {
        guard let b = bps else { return "n/a" }
        if b >= 1_000_000 { return String(format: "%.1fMB/s", Double(b) / 1_000_000) }
        if b >= 1_000 { return String(format: "%.0fKB/s", Double(b) / 1_000) }
        return "\(b)B/s"
    }

    static func usage() {
        print("""
        AirScope Probe — TL-XDR3010 只读调试工具
          airscope-probe login|info|devices|all|wifi|verify
          airscope-probe watch [间隔秒]
          airscope-probe keychain-set|keychain-clear   (密码经 AIRSCOPE_ROUTER_PASSWORD)
        """)
    }
}

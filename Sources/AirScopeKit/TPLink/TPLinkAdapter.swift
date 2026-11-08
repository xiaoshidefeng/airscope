import Foundation

/// TL-XDR3010 易展版适配器：把 TP-Link wire 格式映射到 AirScope 统一模型。
///
/// 数据来源全部为 VERIFIED 端点（docs/tplink/api-catalog.md），只读。
public final class TPLinkAdapter: RouterAdapter {

    private let client: TPClient
    /// 能力来自 docs/tplink 真机验证结论，初始化即固化。
    public let capabilities: RouterCapabilities

    public init(client: TPClient) {
        self.client = client
        var c = RouterCapabilities()
        c.routerInfo = true
        c.deviceDiscovery = true
        c.onlineOnlyList = true
        c.perDeviceTraffic = true
        c.globalTraffic = true
        c.wifiInfo = true
        c.meshTopology = true
        // 累计流量计数器确认不存在（api-catalog §F）——保持 false，UI 诚实显示
        c.signalStrength = false
        self.capabilities = c
    }

    public convenience init(host: String, port: Int = 80,
                            passwordProvider: @escaping @Sendable () async throws -> String) throws {
        self.init(client: try TPClient(host: host, port: port, passwordProvider: passwordProvider))
    }

    // MARK: - RouterAdapter

    public func connect() async throws -> RouterInfo {
        try await client.login()
        let info = try await client.fetchDeviceInfo(force: true)
        return RouterInfo(
            host: client.baseURL.host ?? "",
            vendor: "TP-Link",
            model: info.deviceModel ?? info.deviceName,
            hardwareVersion: info.hwVersion,
            firmwareVersion: info.swVersion
        )
    }

    public func disconnect() async {
        await client.logout()
    }

    /// 在线设备 + 路由器状态一次拿到（合并快照）。
    public func fetchSnapshot() async throws -> ([NetworkDevice], RouterStatus) {
        let snap = try await client.fetchSnapshot()
        let devices = snap.onlineHosts.compactMap(Self.mapDevice)
        let status = Self.mapStatus(snap.wan, snap.wireless)
        return (devices, status)
    }

    public func fetchOnlineDevices() async throws -> [NetworkDevice] {
        let snap = try await client.fetchSnapshot()
        return snap.onlineHosts.compactMap(Self.mapDevice)
    }

    /// 全部已知设备；在线标志 = 该 MAC 是否出现在 online_host。
    /// 为避免两次请求窗口漂移，先取在线快照再取全量表。
    /// MAC 双方都经 MACAddress 归一化后再比对（格式差异不致误判离线）。
    public func fetchAllKnownDevices() async throws -> [NetworkDevice] {
        let snap = try await client.fetchSnapshot()
        let onlineMACs = Set(snap.onlineHosts.compactMap { MACAddress($0.mac)?.raw })
        let all = try await client.fetchAllHosts()
        var devices: [NetworkDevice] = []
        devices.reserveCapacity(all.count)
        for raw in all {
            guard let mac = MACAddress(raw.mac) else {
                NSLog("AirScope TP: 跳过无效 MAC 的 host 条目（ip=%@）", raw.ip ?? "?")
                continue
            }
            guard var device = Self.mapDevice(raw) else { continue } // mac 已合法，必非 nil
            device.isOnline = onlineMACs.contains(mac.raw)
            devices.append(device)
        }
        return devices
    }

    public func fetchRouterStatus() async throws -> RouterStatus {
        let snap = try await client.fetchSnapshot()
        return Self.mapStatus(snap.wan, snap.wireless)
    }

    // MARK: - 映射（纯函数）

    /// 无效 MAC 返回 nil（调用方跳过该条目；绝不为坏数据合成共享身份）。
    static func mapDevice(_ raw: TPHostRaw) -> NetworkDevice? {
        guard let mac = MACAddress(raw.mac) else { return nil }
        let connectionType: ConnectionType = switch raw.type {
        case "0": .wired
        case "1": .wifiMain
        case "2": .wifiGuest
        default: .unknown
        }
        // wifi_mode 仅对无线设备有意义：0 = 2.4G, 1 = 5G
        var band: WiFiBand?
        if connectionType != .wired {
            switch raw.wifiMode {
            case "0": band = .band2G4
            case "1": band = .band5G
            case "2": band = .band6G
            default: band = nil
            }
        }
        return NetworkDevice(
            mac: mac,
            ip: raw.ip,
            hostname: decoded(raw.hostname),
            connectionType: connectionType,
            wifiBand: band,
            parentMAC: raw.parentMac.flatMap(MACAddress.init),
            uploadSpeed: raw.upSpeed.flatMap(Int64.init),
            downloadSpeed: raw.downSpeed.flatMap(Int64.init),
            isCurrentHost: raw.isCurHost == "1",
            isMeshNode: raw.isMesh == "1",
            isBlocked: raw.blocked == "1",
            isOnline: true // online_host 表内即在线
        )
    }

    static func mapStatus(_ wan: TPWanRaw?, _ wireless: TPWirelessRaw?) -> RouterStatus {
        var status = RouterStatus()
        if let w = wan?.network?.wanStatus {
            status.wanConnected = (w.linkStatus ?? 0) == 1
            status.wanIP = w.ipaddr
            status.wanProto = w.proto
            status.uptimeSeconds = w.upTime
            // 单位归一：路由器源字段为 KB/s（见 api-catalog 注记），统一转 B/s。
            // 字段缺失保持 nil（"未上报"≠"零流量"）。
            status.wanUploadBps = w.upSpeed.map { $0 * 1024 }
            status.wanDownloadBps = w.downSpeed.map { $0 * 1024 }
        } else {
            status.wanConnected = false
        }
        var radios: [WiFiInfo.Radio] = []
        if let w = wireless?.wireless?.wlanHost2g, let b = band(w, .band2G4) { radios.append(b) }
        if let w = wireless?.wireless?.wlanHost5g, let b = band(w, .band5G) { radios.append(b) }
        if !radios.isEmpty {
            status.wifi = WiFiInfo(radios: radios, unifiedSSID: JSEncoding.decode(wireless?.wireless?.wlanBs?.ssid ?? ""))
        }
        return status
    }

    private static func band(_ raw: TPWirelessRaw.Band, _ band: WiFiBand) -> WiFiInfo.Radio? {
        WiFiInfo.Radio(
            band: band,
            enabled: raw.enable == "1",
            ssid: JSEncoding.decode(raw.ssid ?? ""),
            channel: raw.channel.flatMap(Int.init),
            bandwidth: raw.bandwidth
        )
    }

    private static func decoded(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        let d = JSEncoding.decode(s)
        return d.isEmpty ? nil : d
    }
}

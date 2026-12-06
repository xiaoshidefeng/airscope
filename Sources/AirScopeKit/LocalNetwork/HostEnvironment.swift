import Foundation
import CoreWLAN
import SystemConfiguration
import Darwin

/// Wi-Fi 链路加密等级（基于 CoreWLAN `CWSecurity` 归一）。
public enum WiFiSecurityLevel: String, Equatable, Sendable {
    case open = "无加密（开放网络）"
    case wep = "WEP（弱加密）"
    case wpa = "WPA"
    case wpa2 = "WPA2"
    case wpa3 = "WPA3"
    case enterprise = "企业级 802.1X"
    case unknown = "未知加密"

    /// 开放网络或已淘汰的 WEP 均视为高风险。
    public var isInsecure: Bool {
        self == .open || self == .wep
    }
}

/// 本机无线网卡实时指标（无需定位权限即可读出 RSSI/底噪/信道/速率/加密）。
public struct LocalWiFiSnapshot: Equatable, Sendable {
    public var interfaceName: String
    public var powerOn: Bool
    public var serviceActive: Bool
    /// macOS 14+ 未授予定位权限时系统返回 nil；UI 需如实标注而非留空。
    public var ssid: String?
    public var rssi: Int
    public var noise: Int
    public var txRateMbps: Double
    public var channel: Int?
    public var band: WiFiBand?
    public var channelWidthMHz: Int?
    public var phyModeLabel: String?
    public var security: WiFiSecurityLevel

    public init(interfaceName: String,
                powerOn: Bool,
                serviceActive: Bool,
                ssid: String? = nil,
                rssi: Int,
                noise: Int,
                txRateMbps: Double,
                channel: Int? = nil,
                band: WiFiBand? = nil,
                channelWidthMHz: Int? = nil,
                phyModeLabel: String? = nil,
                security: WiFiSecurityLevel = .unknown) {
        self.interfaceName = interfaceName
        self.powerOn = powerOn
        self.serviceActive = serviceActive
        self.ssid = ssid
        self.rssi = rssi
        self.noise = noise
        self.txRateMbps = txRateMbps
        self.channel = channel
        self.band = band
        self.channelWidthMHz = channelWidthMHz
        self.phyModeLabel = phyModeLabel
        self.security = security
    }

    /// 信噪比（dB）。典型值：>25 优秀、15-25 良好、<15 易丢包。
    public var snr: Int { rssi - noise }

    /// 信号质量 1…4 档。
    public var signalBars: Int {
        switch rssi {
        case (-55)...: return 4
        case (-67)..<(-55): return 3
        case (-77)..<(-67): return 2
        default: return 1
        }
    }

    public var signalQualityLabel: String {
        switch rssi {
        case (-55)...: "极佳"
        case (-67)..<(-55): "良好"
        case (-75)..<(-67): "一般"
        case (-85)..<(-75): "较弱"
        default: "极弱"
        }
    }

    /// 单行紧凑规格摘要（如 `5GHz · 信道 52 · 40MHz · Wi-Fi 5`）。
    public var specSummary: String {
        var parts: [String] = []
        if let band { parts.append(band.rawValue) }
        if let channel, channel > 0 { parts.append("信道 \(channel)") }
        if let w = channelWidthMHz, w > 0 { parts.append("\(w)MHz") }
        if let phy = phyModeLabel { parts.append(phy) }
        return parts.isEmpty ? "Wi-Fi" : parts.joined(separator: " · ")
    }
}

/// DHCP 租约与 RFC 8910 门户提示（来自系统 SCDynamicStore）。
public struct DHCPLeaseInfo: Equatable, Sendable {
    public var startTime: Date?
    public var expirationTime: Date?
    public var dhcpServer: String?
    public var captivePortalAPIURL: URL?

    public init(startTime: Date? = nil,
                expirationTime: Date? = nil,
                dhcpServer: String? = nil,
                captivePortalAPIURL: URL? = nil) {
        self.startTime = startTime
        self.expirationTime = expirationTime
        self.dhcpServer = dhcpServer
        self.captivePortalAPIURL = captivePortalAPIURL
    }

    /// 租约剩余秒数（过期返回 0，无信息返回 nil）。
    public func remainingSeconds(at now: Date = Date()) -> TimeInterval? {
        guard let exp = expirationTime else { return nil }
        return max(0, exp.timeIntervalSince(now))
    }

    /// 租约总时长（秒）。
    public var totalLeaseSeconds: TimeInterval? {
        guard let start = startTime, let exp = expirationTime, exp > start else { return nil }
        return exp.timeIntervalSince(start)
    }
}

/// 系统代理与 VPN 隧道状态（影响公共 Wi-Fi 安全与认证页能否正常弹出）。
public struct ProxyAndVPNInfo: Equatable, Sendable {
    public var httpProxy: String?
    public var httpsProxy: String?
    public var socksProxy: String?
    public var pacURL: String?
    public var vpnInterfaces: [String]

    public init(httpProxy: String? = nil,
                httpsProxy: String? = nil,
                socksProxy: String? = nil,
                pacURL: String? = nil,
                vpnInterfaces: [String] = []) {
        self.httpProxy = httpProxy
        self.httpsProxy = httpsProxy
        self.socksProxy = socksProxy
        self.pacURL = pacURL
        self.vpnInterfaces = vpnInterfaces
    }

    public var hasSystemProxy: Bool {
        httpProxy != nil || httpsProxy != nil || socksProxy != nil || pacURL != nil
    }

    public var hasVPN: Bool { !vpnInterfaces.isEmpty }
    public var hasActiveTunnelOrProxy: Bool { hasSystemProxy || hasVPN }

    public var summaryLabel: String {
        if hasVPN && hasSystemProxy {
            return "VPN (\(vpnInterfaces.joined(separator: ","))) + 系统代理"
        }
        if hasVPN {
            return "已启用 VPN（\(vpnInterfaces.joined(separator: ", "))）"
        }
        if hasSystemProxy {
            let endpoint = httpsProxy ?? httpProxy ?? socksProxy ?? "PAC"
            return "系统代理开启（\(endpoint)）"
        }
        return "直连（无 VPN / 代理）"
    }
}

/// macOS `CaptiveNetworkAssistant` 在系统存储中的门户状态线索。
public struct CaptiveSystemHint: Equatable, Sendable {
    public var stage: String?
    public var waitingOnUI: Bool
    public var apiURL: URL?

    public init(stage: String? = nil, waitingOnUI: Bool = false, apiURL: URL? = nil) {
        self.stage = stage
        self.waitingOnUI = waitingOnUI
        self.apiURL = apiURL
    }

    /// 系统已明确观测到门户配置，或正在等待用户完成网页认证。
    ///
    /// 只认强信号（WaitingOnUI / 门户 API 地址）。**不能拿 `Stage` 当依据**：
    /// 实测家庭网络也会长期停在 `Evaluate` 而不变成 `Online`，按阶段判定会把家里
    /// 误判成酒店——自动模式下直接进本机观测，连路由器一次都不试。
    public var indicatesPortalNetwork: Bool {
        waitingOnUI || apiURL != nil
    }

    /// 系统的门户探测还没出结论（Evaluate / Probe）：既不能说需要认证，也不能说在线。
    public var isEvaluating: Bool {
        guard !waitingOnUI, apiURL == nil, let stage = stage?.lowercased() else { return false }
        return stage == "evaluate" || stage == "probe"
    }
}

/// 当前网络与已配置受管路由器地址的匹配结果。
public enum RouterNetworkMatch: Equatable, Sendable {
    case sameGateway
    case sameSubnetDifferentGateway
    case differentSubnet
    case unknown
}

/// 公共/酒店网络安全体检项（供概览与诊断复用）。
public struct PublicNetworkCheck: Identifiable, Equatable, Sendable {
    public enum Level: Equatable, Sendable { case good, caution, warning, info }

    public let id: String
    public let title: String
    public let value: String
    public let advice: String?
    public let level: Level

    public init(id: String, title: String, value: String, advice: String? = nil, level: Level) {
        self.id = id
        self.title = title
        self.value = value
        self.advice = advice
        self.level = level
    }
}

/// 本机网络环境快照（完全来自 macOS 本地系统状态，零外发请求）。
public struct LocalNetworkSnapshot: Equatable, Sendable {
    public var capturedAt: Date
    public var primaryInterface: String?
    public var isWiFi: Bool
    public var localIPv4: String?
    public var subnetMask: String?
    public var gatewayIP: String?
    public var localMAC: MACAddress?
    public var dnsServers: [String]
    public var wifi: LocalWiFiSnapshot?
    public var dhcp: DHCPLeaseInfo?
    public var captiveHint: CaptiveSystemHint?
    public var proxyVPN: ProxyAndVPNInfo

    public init(capturedAt: Date = Date(),
                primaryInterface: String? = nil,
                isWiFi: Bool = false,
                localIPv4: String? = nil,
                subnetMask: String? = nil,
                gatewayIP: String? = nil,
                localMAC: MACAddress? = nil,
                dnsServers: [String] = [],
                wifi: LocalWiFiSnapshot? = nil,
                dhcp: DHCPLeaseInfo? = nil,
                captiveHint: CaptiveSystemHint? = nil,
                proxyVPN: ProxyAndVPNInfo = ProxyAndVPNInfo()) {
        self.capturedAt = capturedAt
        self.primaryInterface = primaryInterface
        self.isWiFi = isWiFi
        self.localIPv4 = localIPv4
        self.subnetMask = subnetMask
        self.gatewayIP = gatewayIP
        self.localMAC = localMAC
        self.dnsServers = dnsServers
        self.wifi = wifi
        self.dhcp = dhcp
        self.captiveHint = captiveHint
        self.proxyVPN = proxyVPN
    }

    public var isConnectedToLAN: Bool {
        primaryInterface != nil && localIPv4 != nil
    }

    public var prefixLength: Int? {
        subnetMask.flatMap(HostEnvironment.ipv4PrefixLength)
    }

    /// 网段可容纳的主机数（如 `/24` = 254，酒店常见 `/19` = 8190）。
    public var estimatedSubnetHosts: Int? {
        prefixLength.flatMap(HostEnvironment.estimatedHostCapacity)
    }

    public var isMACRandomized: Bool? {
        localMAC?.isRandomized
    }

    public var captiveAPIURL: URL? {
        captiveHint?.apiURL ?? dhcp?.captivePortalAPIURL
    }

    /// 是否呈现典型公共/酒店 Wi-Fi 特征（门户 API/提示、无加密 Wi-Fi 或大型共享子网）。
    public var isLikelyPublicNetwork: Bool {
        if captiveHint?.indicatesPortalNetwork == true || captiveAPIURL != nil { return true }
        if wifi?.security.isInsecure == true { return true }
        if let hosts = estimatedSubnetHosts, hosts >= 1022 { return true } // /22 及更大共享网段
        return false
    }

    /// 判断当前网络是否可能包含用户配置的受管路由器地址。
    public func matchesConfiguredRouterHost(_ configuredHost: String) -> RouterNetworkMatch {
        let host = configuredHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return .unknown }
        if let gatewayIP, host == gatewayIP { return .sameGateway }
        guard let localIPv4, let subnetMask,
              HostEnvironment.ipv4ToUInt32(host) != nil else {
            return .unknown
        }
        return HostEnvironment.ipv4InSameSubnet(ipA: localIPv4, ipB: host, mask: subnetMask)
            ? .sameSubnetDifferentGateway
            : .differentSubnet
    }

    /// 面向酒店/公共 Wi-Fi 用户的安全与隐私体检结论。
    public var securityChecks: [PublicNetworkCheck] {
        var checks: [PublicNetworkCheck] = []

        if let wifi {
            switch wifi.security {
            case .open:
                checks.append(PublicNetworkCheck(
                    id: "wifi-security",
                    title: "无线加密",
                    value: wifi.security.rawValue,
                    advice: "无线链路无加密，网页认证网络常见此配置；建议仅访问 HTTPS 并保持 VPN/加密代理开启。",
                    level: .warning
                ))
            case .wep:
                checks.append(PublicNetworkCheck(
                    id: "wifi-security",
                    title: "无线加密",
                    value: wifi.security.rawValue,
                    advice: "WEP 已不再安全，建议使用加密隧道传输敏感数据。",
                    level: .warning
                ))
            case .wpa, .wpa2, .wpa3, .enterprise:
                checks.append(PublicNetworkCheck(
                    id: "wifi-security",
                    title: "无线加密",
                    value: wifi.security.rawValue,
                    advice: nil,
                    level: .good
                ))
            case .unknown:
                checks.append(PublicNetworkCheck(
                    id: "wifi-security",
                    title: "无线加密",
                    value: "未识别",
                    advice: nil,
                    level: .info
                ))
            }
        }

        if let randomized = isMACRandomized {
            checks.append(PublicNetworkCheck(
                id: "mac-privacy",
                title: "私有 Wi-Fi 地址",
                value: randomized ? "已启用随机 MAC" : "使用硬件 MAC",
                advice: randomized
                    ? "已向当前网络隐藏真实硬件 MAC。"
                    : "可在系统「Wi-Fi 详情」中开启私有无线局域网地址以降低追踪风险。",
                level: randomized ? .good : .caution
            ))
        }

        if proxyVPN.hasVPN {
            checks.append(PublicNetworkCheck(
                id: "tunnel",
                title: "加密隧道 / 代理",
                value: proxyVPN.summaryLabel,
                advice: "若酒店认证页无法打开，可临时关闭 VPN，完成登录后再恢复。",
                level: .good
            ))
        } else if proxyVPN.hasSystemProxy {
            checks.append(PublicNetworkCheck(
                id: "tunnel",
                title: "加密隧道 / 代理",
                value: proxyVPN.summaryLabel,
                advice: "已启用本地代理；若认证网页打不开或白屏，建议先临时关闭代理完成酒店认证。",
                level: .info
            ))
        } else {
            let warn = wifi?.security.isInsecure == true
            checks.append(PublicNetworkCheck(
                id: "tunnel",
                title: "加密隧道 / 代理",
                value: "直连（未开启 VPN / 代理）",
                advice: warn ? "当前为开放 Wi-Fi，处理账号或工作数据时建议开启 VPN。" : nil,
                level: warn ? .caution : .info
            ))
        }

        if let prefix = prefixLength, let hosts = estimatedSubnetHosts {
            let isLarge = hosts >= 1022
            checks.append(PublicNetworkCheck(
                id: "subnet-scale",
                title: "网段规模",
                value: "/\(prefix)（可容纳约 \(hosts) 台设备）",
                advice: isLarge
                    ? "典型酒店/公共大型共享网段；建议关闭「文件共享」并将隔空投送设为「仅限联系人」。"
                    : nil,
                level: isLarge ? .caution : .info
            ))
        }

        if !dnsServers.isEmpty {
            let text = dnsServers.prefix(2).joined(separator: ", ")
            let gatewayDNS = gatewayIP.map { dnsServers.contains($0) } ?? false
            checks.append(PublicNetworkCheck(
                id: "dns",
                title: "DNS 服务器",
                value: text,
                advice: gatewayDNS ? "由当前网关代管 DNS（认证门户常用此方式劫持首访域名）。" : nil,
                level: .info
            ))
        }

        return checks
    }

    /// 演示/UI 验收用酒店网页认证网络快照（供 `-simulateHotel` 开发钩子使用）。
    public static func simulatedHotelDemo(needsPortal: Bool = true) -> LocalNetworkSnapshot {
        let now = Date()
        return LocalNetworkSnapshot(
            capturedAt: now,
            primaryInterface: "en0",
            isWiFi: true,
            localIPv4: "192.168.52.210",
            subnetMask: "255.255.224.0",
            gatewayIP: "192.168.32.1",
            localMAC: MACAddress("a2:3b:c5:f0:0e:2e"),
            dnsServers: ["114.114.114.114", "202.96.209.5"],
            wifi: LocalWiFiSnapshot(
                interfaceName: "en0",
                powerOn: true,
                serviceActive: true,
                ssid: nil,
                rssi: -63,
                noise: -94,
                txRateMbps: 240,
                channel: 52,
                band: .band5G,
                channelWidthMHz: 40,
                phyModeLabel: "Wi-Fi 5 (802.11ac)",
                security: .open
            ),
            dhcp: DHCPLeaseInfo(
                startTime: now.addingTimeInterval(-1200),
                expirationTime: now.addingTimeInterval(2400),
                dhcpServer: "192.168.32.1",
                captivePortalAPIURL: URL(string: "https://portal.hotel-demo.local/captive_portal_api.php")
            ),
            captiveHint: CaptiveSystemHint(
                stage: needsPortal ? "Evaluate" : "Online",
                waitingOnUI: needsPortal,
                apiURL: URL(string: "https://portal.hotel-demo.local/captive_portal_api.php")
            ),
            proxyVPN: ProxyAndVPNInfo(
                httpProxy: "127.0.0.1:7890",
                httpsProxy: "127.0.0.1:7890",
                socksProxy: "127.0.0.1:7890"
            )
        )
    }
}

/// 读取当前 macOS 本机网络环境（纯只读、零外部请求、无需定位权限）。
public enum HostEnvironment {

    /// 采集一次完整的本机网络快照。
    public static func capture(now: Date = Date()) -> LocalNetworkSnapshot {
        guard let store = SCDynamicStoreCreate(nil, "AirScope.HostEnvironment" as CFString, nil, nil) else {
            return LocalNetworkSnapshot(capturedAt: now)
        }

        let globalIPv4 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let primaryIface = globalIPv4?["PrimaryInterface"] as? String
        let primaryService = globalIPv4?["PrimaryService"] as? String
        let gatewayIP = globalIPv4?["Router"] as? String

        var localIPv4: String?
        var subnetMask: String?
        if let iface = primaryIface,
           let ifaceIPv4 = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(iface)/IPv4" as CFString) as? [String: Any] {
            localIPv4 = (ifaceIPv4["Addresses"] as? [String])?.first
            subnetMask = (ifaceIPv4["SubnetMasks"] as? [String])?.first
        }

        let dnsDict = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        let dnsServers = dnsDict?["ServerAddresses"] as? [String] ?? []

        let proxyDict = SCDynamicStoreCopyValue(store, "State:/Network/Global/Proxies" as CFString) as? [String: Any]
        let vpnIfaces = detectActiveVPNInterfaces(store: store, primaryInterface: primaryIface)
        let proxyVPN = parseProxyAndVPN(proxiesDict: proxyDict, vpnInterfaces: vpnIfaces)

        var dhcp: DHCPLeaseInfo?
        var captiveAPIURL: URL?
        if let svc = primaryService {
            if let cpDict = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(svc)/CaptivePortal" as CFString) as? [String: Any],
               let rawURL = cpDict["URL"] as? String {
                captiveAPIURL = URL(string: rawURL)
            }
            if let dhcpDict = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(svc)/DHCP" as CFString) as? [String: Any] {
                dhcp = parseDHCP(dict: dhcpDict, fallbackCaptiveURL: captiveAPIURL)
                if captiveAPIURL == nil { captiveAPIURL = dhcp?.captivePortalAPIURL }
            }
        }

        var captiveHint: CaptiveSystemHint?
        if let iface = primaryIface {
            let cnDict = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(iface)/CaptiveNetwork" as CFString) as? [String: Any]
            let stage = cnDict?["Stage"] as? String
            let waiting = (cnDict?["WaitingOnUI"] as? Bool) ?? false
            if stage != nil || waiting || captiveAPIURL != nil {
                captiveHint = CaptiveSystemHint(stage: stage, waitingOnUI: waiting, apiURL: captiveAPIURL)
            }
        }

        let wifi = readCoreWLAN(preferredInterface: primaryIface)
        let isWiFi = (wifi != nil && (primaryIface == nil || wifi?.interfaceName == primaryIface))
        let localMAC = primaryIface.flatMap(readInterfaceMAC)

        return LocalNetworkSnapshot(
            capturedAt: now,
            primaryInterface: primaryIface,
            isWiFi: isWiFi,
            localIPv4: localIPv4,
            subnetMask: subnetMask,
            gatewayIP: gatewayIP,
            localMAC: localMAC,
            dnsServers: dnsServers,
            wifi: isWiFi ? wifi : nil,
            dhcp: dhcp,
            captiveHint: captiveHint,
            proxyVPN: proxyVPN
        )
    }

    // MARK: - CoreWLAN

    private static func readCoreWLAN(preferredInterface: String?) -> LocalWiFiSnapshot? {
        let client = CWWiFiClient.shared()
        let iface = preferredInterface.flatMap { client.interface(withName: $0) } ?? client.interface()
        guard let iface, let name = iface.interfaceName else { return nil }
        guard iface.powerOn(), iface.serviceActive() else { return nil }

        let ch = iface.wlanChannel()
        let band: WiFiBand? = ch.flatMap { channel in
            switch channel.channelBand {
            case .band2GHz: .band2G4
            case .band5GHz: .band5G
            case .band6GHz: .band6G
            default: nil
            }
        }
        let widthMHz: Int? = ch.flatMap { channel in
            switch channel.channelWidth {
            case .width20MHz: 20
            case .width40MHz: 40
            case .width80MHz: 80
            case .width160MHz: 160
            default: nil
            }
        }
        let phyLabel: String? = switch iface.activePHYMode() {
        case .mode11a: "802.11a"
        case .mode11b: "802.11b"
        case .mode11g: "802.11g"
        case .mode11n: "Wi-Fi 4 (802.11n)"
        case .mode11ac: "Wi-Fi 5 (802.11ac)"
        case .mode11ax: "Wi-Fi 6 (802.11ax)"
        case .modeNone: nil
        @unknown default: nil
        }

        let sec: WiFiSecurityLevel = switch iface.security() {
        case .none: .open
        case .WEP: .wep
        case .wpaPersonal, .wpaPersonalMixed: .wpa
        case .wpa2Personal, .personal: .wpa2
        case .wpa3Personal, .wpa3Transition: .wpa3
        case .wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .enterprise, .wpa3Enterprise, .dynamicWEP: .enterprise
        default: .unknown
        }

        return LocalWiFiSnapshot(
            interfaceName: name,
            powerOn: iface.powerOn(),
            serviceActive: iface.serviceActive(),
            ssid: iface.ssid()?.nonEmpty,
            rssi: iface.rssiValue(),
            noise: iface.noiseMeasurement(),
            txRateMbps: iface.transmitRate(),
            channel: ch?.channelNumber,
            band: band,
            channelWidthMHz: widthMHz,
            phyModeLabel: phyLabel,
            security: sec
        )
    }

    // MARK: - 接口硬件/随机 MAC 读取

    private static func readInterfaceMAC(interfaceName: String) -> MACAddress? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            if let addr = cur.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               String(cString: cur.pointee.ifa_name) == interfaceName {
                let sdl = addr.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { $0.pointee }
                if sdl.sdl_alen == 6 {
                    let nlen = Int(sdl.sdl_nlen)
                    var rawBytes = [UInt8](repeating: 0, count: 6)
                    let basePtr = UnsafeRawPointer(addr)
                        .advanced(by: MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) ?? 8)
                        .assumingMemoryBound(to: UInt8.self)
                    for i in 0..<6 { rawBytes[i] = basePtr[nlen + i] }
                    let hex = rawBytes.map { String(format: "%02x", $0) }.joined()
                    return MACAddress(hex)
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return nil
    }

    // MARK: - VPN 识别（过滤掉 macOS 自带仅含 fe80:: 的 utun 系统接口）

    private static func detectActiveVPNInterfaces(store: SCDynamicStore, primaryInterface: String?) -> [String] {
        var found = Set<String>()

        if let primary = primaryInterface,
           primary.hasPrefix("utun") || primary.hasPrefix("ppp") || primary.hasPrefix("ipsec") {
            found.insert(primary)
        }

        // SystemConfiguration 中的显式 VPN 服务
        if let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/VPN" as CFString) as? [String] {
            for key in keys {
                if let dict = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                   let iface = dict["InterfaceName"] as? String {
                    found.insert(iface)
                }
            }
        }

        // 拥有 IPv4 地址（非仅 fe80:: link-local）且处于 UP+RUNNING 的隧道接口
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            defer { freeifaddrs(ifaddr) }
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = ptr {
                let name = String(cString: cur.pointee.ifa_name)
                let flags = Int32(cur.pointee.ifa_flags)
                let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
                if isUp,
                   (name.hasPrefix("utun") || name.hasPrefix("ppp") || name.hasPrefix("ipsec")),
                   let addr = cur.pointee.ifa_addr,
                   addr.pointee.sa_family == UInt8(AF_INET) {
                    found.insert(name)
                }
                ptr = cur.pointee.ifa_next
            }
        }

        return found.sorted()
    }

    // MARK: - 纯解析函数（单元测试覆盖）

    public static func parseProxyAndVPN(proxiesDict: [String: Any]?,
                                        vpnInterfaces: [String] = []) -> ProxyAndVPNInfo {
        guard let d = proxiesDict else {
            return ProxyAndVPNInfo(vpnInterfaces: vpnInterfaces)
        }
        func endpoint(enableKey: String, hostKey: String, portKey: String) -> String? {
            guard (d[enableKey] as? NSNumber)?.intValue == 1,
                  let host = (d[hostKey] as? String)?.nonEmpty else { return nil }
            if let port = (d[portKey] as? NSNumber)?.intValue, port > 0 {
                return "\(host):\(port)"
            }
            return host
        }
        let pacEnabled = (d["ProxyAutoConfigEnable"] as? NSNumber)?.intValue == 1
        let pacURL = pacEnabled ? (d["ProxyAutoConfigURLString"] as? String)?.nonEmpty : nil
        return ProxyAndVPNInfo(
            httpProxy: endpoint(enableKey: "HTTPEnable", hostKey: "HTTPProxy", portKey: "HTTPPort"),
            httpsProxy: endpoint(enableKey: "HTTPSEnable", hostKey: "HTTPSProxy", portKey: "HTTPSPort"),
            socksProxy: endpoint(enableKey: "SOCKSEnable", hostKey: "SOCKSProxy", portKey: "SOCKSPort"),
            pacURL: pacURL,
            vpnInterfaces: vpnInterfaces
        )
    }

    public static func parseDHCP(dict: [String: Any], fallbackCaptiveURL: URL? = nil) -> DHCPLeaseInfo {
        let start = dict["LeaseStartTime"] as? Date
        let exp = dict["LeaseExpirationTime"] as? Date
        let server = (dict["Option_54"] as? Data).flatMap(parseDHCPServerIP)
        let opt114 = (dict["Option_114"] as? Data).flatMap(parseDHCPCaptiveURL)
        return DHCPLeaseInfo(
            startTime: start,
            expirationTime: exp,
            dhcpServer: server,
            captivePortalAPIURL: fallbackCaptiveURL ?? opt114
        )
    }

    /// DHCP Option 54（4 字节 IPv4）。
    public static func parseDHCPServerIP(option54: Data) -> String? {
        guard option54.count == 4 else { return nil }
        return option54.map(String.init).joined(separator: ".")
    }

    /// DHCP Option 114（RFC 8910 Captive-Portal API URI，UTF-8 字节串，允许末尾 NUL）。
    public static func parseDHCPCaptiveURL(option114: Data) -> URL? {
        var bytes = option114
        while bytes.last == 0 { bytes.removeLast() }
        guard let str = String(data: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: str),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return url
    }

    // MARK: - IPv4 / 子网数学（纯函数）

    public static func ipv4ToUInt32(_ ip: String) -> UInt32? {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard let octet = UInt8(part) else { return nil }
            result = (result << 8) | UInt32(octet)
        }
        return result
    }

    public static func ipv4PrefixLength(mask: String) -> Int? {
        guard let m = ipv4ToUInt32(mask) else { return nil }
        // 合法子网掩码必须是连续的 1 后跟连续的 0
        let inv = ~m
        guard (inv & (inv &+ 1)) == 0 else { return nil }
        return m.nonzeroBitCount
    }

    public static func estimatedHostCapacity(prefixLength: Int) -> Int? {
        guard (1...32).contains(prefixLength) else { return nil }
        let hostBits = 32 - prefixLength
        if hostBits <= 1 { return 1 << hostBits }
        return (1 << hostBits) - 2
    }

    public static func ipv4InSameSubnet(ipA: String, ipB: String, mask: String) -> Bool {
        guard let a = ipv4ToUInt32(ipA),
              let b = ipv4ToUInt32(ipB),
              let m = ipv4ToUInt32(mask) else {
            return false
        }
        return (a & m) == (b & m)
    }
}

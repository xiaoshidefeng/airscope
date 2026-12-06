import Testing
import Foundation
@testable import AirScopeKit

/// 系统代理 / VPN 状态解析（纯函数）。
@Suite("代理与 VPN 状态解析")
struct ProxyVPNParsingTests {

    @Test("全部关闭 → 直连")
    func allDisabled() {
        let dict: [String: Any] = [
            "HTTPEnable": 0,
            "HTTPSEnable": 0,
            "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0,
        ]
        let info = HostEnvironment.parseProxyAndVPN(proxiesDict: dict, vpnInterfaces: [])
        #expect(!info.hasSystemProxy)
        #expect(!info.hasVPN)
        #expect(!info.hasActiveTunnelOrProxy)
        #expect(info.summaryLabel.contains("直连"))
    }

    @Test("本地 HTTP/HTTPS/SOCKS 代理（如 127.0.0.1:7890）")
    func localProxy() {
        let dict: [String: Any] = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 7890,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 7890,
            "SOCKSEnable": 1,
            "SOCKSProxy": "127.0.0.1",
            "SOCKSPort": 7890,
        ]
        let info = HostEnvironment.parseProxyAndVPN(proxiesDict: dict, vpnInterfaces: [])
        #expect(info.httpProxy == "127.0.0.1:7890")
        #expect(info.httpsProxy == "127.0.0.1:7890")
        #expect(info.socksProxy == "127.0.0.1:7890")
        #expect(info.hasSystemProxy)
        #expect(info.summaryLabel.contains("系统代理"))
    }

    @Test("PAC 自动配置脚本")
    func pacEnabled() {
        let dict: [String: Any] = [
            "HTTPEnable": 0,
            "ProxyAutoConfigEnable": 1,
            "ProxyAutoConfigURLString": "http://127.0.0.1:50671/commands/pac",
        ]
        let info = HostEnvironment.parseProxyAndVPN(proxiesDict: dict, vpnInterfaces: [])
        #expect(info.pacURL?.contains("pac") == true)
        #expect(info.hasSystemProxy)
    }

    @Test("VPN 隧道接口识别")
    func vpnInterfaces() {
        let info = HostEnvironment.parseProxyAndVPN(
            proxiesDict: nil,
            vpnInterfaces: ["utun8", "ppp0"]
        )
        #expect(info.hasVPN)
        #expect(!info.hasSystemProxy)
        #expect(info.hasActiveTunnelOrProxy)
        #expect(info.summaryLabel.contains("VPN"))
    }
}

/// DHCP 解析（Option 114 RFC 8910 门户 URI / Option 54 服务器 IP / 租约时间）。
@Suite("DHCP 解析")
struct DHCPParsingTests {

    @Test("Option 114 标准 UTF-8 URL")
    func option114Standard() {
        let data = Data("https://portal.hotel-demo.local/captive_portal_api.php".utf8)
        let url = HostEnvironment.parseDHCPCaptiveURL(option114: data)
        #expect(url?.host == "portal.hotel-demo.local")
        #expect(url?.path == "/captive_portal_api.php")
    }

    @Test("Option 114 带末尾 NUL 填充（部分路由器实现）")
    func option114TrailingNull() {
        var data = Data("http://portal.example.com/api".utf8)
        data.append(contentsOf: [0, 0])
        let url = HostEnvironment.parseDHCPCaptiveURL(option114: data)
        #expect(url?.host == "portal.example.com")
    }

    @Test("Option 114 非法内容被丢弃（FTP scheme / 二进制垃圾）")
    func option114Invalid() {
        #expect(HostEnvironment.parseDHCPCaptiveURL(option114: Data("ftp://x".utf8)) == nil)
        #expect(HostEnvironment.parseDHCPCaptiveURL(option114: Data([0xDE, 0xAD, 0xBE, 0xEF])) == nil)
        #expect(HostEnvironment.parseDHCPCaptiveURL(option114: Data("https://".utf8)) == nil)
    }

    @Test("Option 54 → DHCP 服务器 IPv4")
    func option54() {
        // 192.168.32.1（合成示例）
        let data = Data([0xC0, 0xA8, 0x20, 0x01])
        #expect(HostEnvironment.parseDHCPServerIP(option54: data) == "192.168.32.1")
        #expect(HostEnvironment.parseDHCPServerIP(option54: Data([0x7F, 0x00, 0x00, 0x01])) == "127.0.0.1")
        #expect(HostEnvironment.parseDHCPServerIP(option54: Data([1, 2, 3])) == nil)
    }

    @Test("租约解析：起止时间与服务器/门户字段")
    func leaseParsing() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let exp = start.addingTimeInterval(3600)
        let dict: [String: Any] = [
            "LeaseStartTime": start,
            "LeaseExpirationTime": exp,
            "Option_54": Data([0xC0, 0xA8, 0x20, 0x01]),
            "Option_114": Data("https://portal.hotel-demo.local/api".utf8),
        ]
        let lease = HostEnvironment.parseDHCP(dict: dict)
        #expect(lease.startTime == start)
        #expect(lease.expirationTime == exp)
        #expect(lease.dhcpServer == "192.168.32.1")
        #expect(lease.captivePortalAPIURL?.host == "portal.hotel-demo.local")
    }

    @Test("租约剩余时间：过期归零，不出现负数")
    func leaseRemaining() {
        let exp = Date().addingTimeInterval(-100) // 已过期
        let lease = DHCPLeaseInfo(expirationTime: exp)
        #expect(lease.remainingSeconds() == 0)

        let future = DHCPLeaseInfo(expirationTime: Date().addingTimeInterval(600))
        let rem = future.remainingSeconds() ?? 0
        #expect(rem > 590 && rem <= 600)
    }
}

/// IPv4 与子网数学（网段识别，用于自动判定"离开家庭受管网络"）。
@Suite("IPv4 子网数学")
struct SubnetMathTests {

    @Test("IPv4 → UInt32")
    func toUInt32() {
        #expect(HostEnvironment.ipv4ToUInt32("192.168.32.1") == 0xC0A82001)
        #expect(HostEnvironment.ipv4ToUInt32("0.0.0.0") == 0)
        #expect(HostEnvironment.ipv4ToUInt32("255.255.255.255") == UInt32.max)
        #expect(HostEnvironment.ipv4ToUInt32("999.1.1.1") == nil)
        #expect(HostEnvironment.ipv4ToUInt32("192.168.1") == nil)
        #expect(HostEnvironment.ipv4ToUInt32("192.168.1.1.1") == nil)
    }

    @Test("子网掩码 → 前缀长度（非法掩码拒绝）")
    func prefixLength() {
        #expect(HostEnvironment.ipv4PrefixLength(mask: "255.255.255.0") == 24)
        #expect(HostEnvironment.ipv4PrefixLength(mask: "255.255.224.0") == 19) // 酒店大网段
        #expect(HostEnvironment.ipv4PrefixLength(mask: "255.255.0.0") == 16)
        #expect(HostEnvironment.ipv4PrefixLength(mask: "255.255.255.255") == 32)
        #expect(HostEnvironment.ipv4PrefixLength(mask: "255.0.255.0") == nil) // 不连续
    }

    @Test("同网段判定（家庭 192.168.1.x /24 vs 酒店 192.168.148.x /19）")
    func sameSubnet() {
        // 家庭：同一 /24
        #expect(HostEnvironment.ipv4InSameSubnet(ipA: "192.168.1.100", ipB: "192.168.1.1", mask: "255.255.255.0"))
        // 酒店（合成 /19 示例）：网段覆盖 192.168.32.0 – 192.168.63.255，
        // 网关 192.168.32.1 与本机 192.168.52.210 同网段（与真实酒店拓扑同构）
        #expect(HostEnvironment.ipv4InSameSubnet(ipA: "192.168.52.210", ipB: "192.168.32.1", mask: "255.255.224.0"))
        #expect(HostEnvironment.ipv4InSameSubnet(ipA: "192.168.52.210", ipB: "192.168.36.77", mask: "255.255.224.0"))
        // 家庭网关 192.168.1.1 在 /19 之外 → 不同网段
        #expect(!HostEnvironment.ipv4InSameSubnet(ipA: "192.168.52.210", ipB: "192.168.1.1", mask: "255.255.224.0"))
    }

    @Test("网段主机容量估算")
    func hostCapacity() {
        #expect(HostEnvironment.estimatedHostCapacity(prefixLength: 24) == 254)
        #expect(HostEnvironment.estimatedHostCapacity(prefixLength: 19) == 8190)
        #expect(HostEnvironment.estimatedHostCapacity(prefixLength: 32) == 1)
        #expect(HostEnvironment.estimatedHostCapacity(prefixLength: 0) == nil)
        #expect(HostEnvironment.estimatedHostCapacity(prefixLength: 33) == nil)
    }
}

/// 快照综合判定：公共网络特征、路由器网段匹配、安全体检生成。
@Suite("本机网络快照综合判定")
struct LocalNetworkSnapshotTests {

    @Test("酒店模拟快照：识别为公共网络 + 网关与配置路由器不同网段")
    func hotelSnapshotDetection() {
        let snap = LocalNetworkSnapshot.simulatedHotelDemo()
        #expect(snap.isLikelyPublicNetwork)
        #expect(snap.captiveHint?.indicatesPortalNetwork == true)
        #expect(snap.matchesConfiguredRouterHost("192.168.1.1") == .differentSubnet)
        #expect(snap.estimatedSubnetHosts == 8190)
        #expect(snap.isMACRandomized == true)
        #expect(snap.dhcp?.remainingSeconds().map { $0 > 0 } == true)
    }

    @Test("家庭网络快照：同网关 → 匹配受管路由器")
    func homeSnapshotMatching() {
        let home = LocalNetworkSnapshot(
            primaryInterface: "en0",
            isWiFi: true,
            localIPv4: "192.168.1.100",
            subnetMask: "255.255.255.0",
            gatewayIP: "192.168.1.1",
            dnsServers: ["192.168.1.1"]
        )
        #expect(home.matchesConfiguredRouterHost("192.168.1.1") == .sameGateway)
        #expect(home.matchesConfiguredRouterHost("192.168.1.2") == .sameSubnetDifferentGateway)
        #expect(home.matchesConfiguredRouterHost("10.0.0.1") == .differentSubnet)
        #expect(!home.isLikelyPublicNetwork)
    }

    @Test("系统门户阶段停在 Evaluate 但没有强信号：不算门户网络（家庭网络实测如此）")
    func evaluatingStageIsNotPortal() {
        // 回归：按「Stage != Online」判定会让家庭网络被当成酒店，
        // 自动模式下连路由器一次都不试
        let home = LocalNetworkSnapshot(
            primaryInterface: "en0",
            isWiFi: true,
            localIPv4: "192.168.1.101",
            subnetMask: "255.255.255.0",
            gatewayIP: "192.168.1.1",
            captiveHint: CaptiveSystemHint(stage: "Evaluate", waitingOnUI: false)
        )
        #expect(home.captiveHint?.indicatesPortalNetwork == false)
        #expect(home.captiveHint?.isEvaluating == true)
        #expect(!home.isLikelyPublicNetwork)
        #expect(home.matchesConfiguredRouterHost("192.168.1.1") == .sameGateway)

        // 等待用户登录 / 下发门户 API 才是强信号
        #expect(CaptiveSystemHint(stage: "Evaluate", waitingOnUI: true).indicatesPortalNetwork)
        #expect(CaptiveSystemHint(stage: "Online",
                                 apiURL: URL(string: "https://portal.example/api")).indicatesPortalNetwork)
        #expect(!CaptiveSystemHint(stage: "Online").isEvaluating)
    }

    @Test("安全体检：开放 Wi-Fi + 随机 MAC → 高风险与良好项并存")
    func securityChecksOpenWiFi() {
        let snap = LocalNetworkSnapshot.simulatedHotelDemo()
        let checks = snap.securityChecks
        let titles = checks.map(\.title)
        #expect(titles.contains("无线加密"))
        #expect(titles.contains("私有 Wi-Fi 地址"))
        #expect(titles.contains("网段规模"))
        // 模拟快照是开放网络 → warning 级
        let wifiCheck = checks.first { $0.id == "wifi-security" }
        #expect(wifiCheck?.level == .warning)
        // 模拟快照的 a2: 前缀 MAC 置了本地管理位 → 已随机化 → good
        let macCheck = checks.first { $0.id == "mac-privacy" }
        #expect(macCheck?.level == .good)
        // /19 大网段 → caution
        let subnetCheck = checks.first { $0.id == "subnet-scale" }
        #expect(subnetCheck?.level == .caution)
    }

    @Test("安全体检：未随机化硬件 MAC → caution 提示")
    func securityChecksHardwareMAC() {
        let snap = LocalNetworkSnapshot(
            primaryInterface: "en0",
            isWiFi: true,
            localIPv4: "192.168.1.100",
            subnetMask: "255.255.255.0",
            gatewayIP: "192.168.1.1",
            localMAC: MACAddress("3c:22:fb:ee:55:06"), // 0x3c 未置本地管理位 → 硬件 MAC
            dnsServers: []
        )
        let macCheck = snap.securityChecks.first { $0.id == "mac-privacy" }
        #expect(macCheck?.level == .caution)
    }

    @Test("安全体检：WPA3 + 随机 MAC + VPN → 全绿")
    func securityChecksGoodCase() {
        let snap = LocalNetworkSnapshot(
            primaryInterface: "en0",
            isWiFi: true,
            localIPv4: "192.168.1.100",
            subnetMask: "255.255.255.0",
            gatewayIP: "192.168.1.1",
            localMAC: MACAddress("a2:3b:c5:f0:0e:2e"),
            dnsServers: ["192.168.1.1"],
            wifi: LocalWiFiSnapshot(
                interfaceName: "en0", powerOn: true, serviceActive: true,
                ssid: "Home-5G", rssi: -50, noise: -92, txRateMbps: 866,
                channel: 36, band: .band5G, channelWidthMHz: 80,
                phyModeLabel: "Wi-Fi 6 (802.11ax)", security: .wpa3
            ),
            proxyVPN: ProxyAndVPNInfo(vpnInterfaces: ["utun8"])
        )
        let checks = snap.securityChecks
        #expect(checks.allSatisfy { $0.level == .good || $0.level == .info })
    }
}

/// Wi-Fi 链路指标档位映射。
@Suite("Wi-Fi 链路指标")
struct LocalWiFiSnapshotTests {

    @Test("RSSI 分档与信号条数")
    func signalBands() {
        func make(_ rssi: Int, _ noise: Int = -92) -> LocalWiFiSnapshot {
            LocalWiFiSnapshot(
                interfaceName: "en0", powerOn: true, serviceActive: true,
                rssi: rssi, noise: noise, txRateMbps: 0
            )
        }
        #expect(make(-42).signalBars == 4)
        #expect(make(-60).signalBars == 3)
        #expect(make(-70).signalBars == 2)
        #expect(make(-85).signalBars == 1)
        #expect(make(-42).signalQualityLabel == "极佳")
        #expect(make(-60).signalQualityLabel == "良好")
        #expect(make(-80).signalQualityLabel == "较弱")  // -85 以下才是"极弱"
        #expect(make(-90).signalQualityLabel == "极弱")
        // SNR
        #expect(make(-50, -92).snr == 42)
    }

    @Test("规格摘要组装（频段/信道/带宽/协议）")
    func specSummary() {
        let wifi = LocalWiFiSnapshot(
            interfaceName: "en0", powerOn: true, serviceActive: true,
            rssi: -63, noise: -94, txRateMbps: 240,
            channel: 52, band: .band5G, channelWidthMHz: 40,
            phyModeLabel: "Wi-Fi 5 (802.11ac)", security: .open
        )
        #expect(wifi.specSummary == "5GHz · 信道 52 · 40MHz · Wi-Fi 5 (802.11ac)")

        let bare = LocalWiFiSnapshot(
            interfaceName: "en0", powerOn: true, serviceActive: true,
            rssi: -60, noise: -90, txRateMbps: 0
        )
        #expect(bare.specSummary == "Wi-Fi")
    }

    @Test("加密等级安全性归类")
    func securityLevels() {
        #expect(WiFiSecurityLevel.open.isInsecure)
        #expect(WiFiSecurityLevel.wep.isInsecure)
        #expect(!WiFiSecurityLevel.wpa3.isInsecure)
        #expect(!WiFiSecurityLevel.enterprise.isInsecure)
    }
}

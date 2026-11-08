import Foundation
import Testing
@testable import AirScopeKit

/// fixture：来自真机响应结构（MAC/IP/主机名已全部替换为虚构值），与 raw/ 结构一致。
private let onlineHostFixture = """
{"hosts_info":{"online_host":[
  {"host_info_6":{"mac":"11-22-33-44-55-66","parent_mac":"aa-bb-cc-dd-ee-ff","is_mesh":"0","wifi_mode":"0","type":"1","blocked":"0","ip":"192.168.1.102","hostname":"smart%2Dplug%2Ddemo%5Fiot660","up_speed":"0","down_speed":"0","up_limit":"0","down_limit":"0","is_cur_host":"0","ssid":"","forbid_domain":"","limit_time":"","plan_rule":[]}},
  {"host_info_4":{"mac":"06-aa-bb-cc-dd-01","parent_mac":"aa-bb-cc-dd-ee-ff","is_mesh":"0","wifi_mode":"1","type":"1","blocked":"0","ip":"192.168.1.105","hostname":"","up_speed":"12231","down_speed":"5477000","up_limit":"0","down_limit":"0","is_cur_host":"1","ssid":"","forbid_domain":"","limit_time":"","plan_rule":[]}},
  {"host_info_1":{"mac":"22-33-44-55-66-77","parent_mac":"aa-bb-cc-dd-ee-ff","is_mesh":"0","wifi_mode":"1","type":"1","blocked":"0","ip":"192.168.1.106","hostname":"game-console","up_speed":"434908","down_speed":"11802570","up_limit":"0","down_limit":"0","is_cur_host":"0","ssid":"","forbid_domain":"","limit_time":"","plan_rule":[]}},
  {"host_info_0":{"mac":"33-44-55-66-77-88","parent_mac":"","is_mesh":"0","wifi_mode":"0","type":"0","blocked":"0","ip":"192.168.1.108","hostname":"desktop-pc","up_speed":"1024","down_speed":"2048","up_limit":"0","down_limit":"0","is_cur_host":"0","ssid":"","forbid_domain":"","limit_time":"","plan_rule":[]}},
  {"host_info_2":{"mac":"44-55-66-77-88-99","parent_mac":"aa-bb-cc-dd-ee-ff","is_mesh":"0","wifi_mode":"0","type":"2","blocked":"0","ip":"192.168.1.109","hostname":"guest-phone","up_speed":"10","down_speed":"20","up_limit":"0","down_limit":"0","is_cur_host":"0","ssid":"","forbid_domain":"","limit_time":"","plan_rule":[]}}
]},"network":{"wan_status":{"ipaddr":"192.168.0.162","netmask":"255.255.255.0","gateway":"192.168.0.1","pri_dns":"192.168.0.1","snd_dns":"0.0.0.0","link_status":1,"error_code":0,"proto":"dhcp","up_time":2892743,"up_speed":83,"down_speed":401,"phy_status":1},"wan_status_2":{"ipaddr":"0.0.0.0","link_status":0}},"wireless":{"wlan_host_2g":{"enable":"1","ssid":"Home%2D2G%5FDemo","ssidbrd":"1","encryption":"0","key":"","channel":"0","mode":"9","bandwidth":"0","power":"0","isolate":"0","turboon":"0","auth":"0","cipher":"1","twt":"0","ofdma":"0"},"wlan_host_5g":{"enable":"1","ssid":"Home%2D5G%5FDemo","channel":"0","bandwidth":"0"},"wlan_bs":{"wifi_enable":"1","bs_enable":"1","ssid":"Home-Demo","key":"SECRET-NEVER-STORED"}},"error_code":0}
"""

@Suite("TPModels 解析")
struct TPModelsTests {

    private func decodeRoot() throws -> [String: Any] {
        let data = Data(onlineHostFixture.utf8)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    @Test("在线设备解析（动态键拍平 + 字段映射）")
    func hostsDecoding() throws {
        let root = try decodeRoot()
        // 与 TPClient 相同的解码调用链
        let online = TPDecode.flattenHosts(
            decodeSub(TPOnlineHostsRaw.self, from: root, key: "hosts_info")?.hostsInfo?.onlineHost)
        #expect(online.count == 5)

        let devices = online.compactMap(TPLinkAdapter.mapDevice)
        let byMac = Dictionary(uniqueKeysWithValues: devices.map { ($0.mac.raw, $0) })

        // 智能插座：2.4G 主网，URL 编码主机名已解码
        let plug = try #require(byMac["112233445566"])
        #expect(plug.wifiBand == .band2G4)
        #expect(plug.connectionType == .wifiMain)
        #expect(plug.hostname == "smart-plug-demo_iot660")

        // 本机：随机 MAC + 5G + 速率
        let me = try #require(byMac["06aabbccdd01"])
        #expect(me.isCurrentHost)
        #expect(me.mac.isRandomized)
        #expect(me.wifiBand == .band5G)
        #expect(me.downloadSpeed == 5_477_000)

        // 游戏主机
        let console = try #require(byMac["223344556677"])
        #expect(console.hostname == "game-console")
        #expect(console.uploadSpeed == 434_908)

        // 有线设备：无频段
        let desktop = try #require(byMac["334455667788"])
        #expect(desktop.connectionType == .wired)
        #expect(desktop.wifiBand == nil)

        // 访客网络
        let guest = try #require(byMac["445566778899"])
        #expect(guest.connectionType == .wifiGuest)
    }

    @Test("WAN 速率单位归一（KB/s → B/s）")
    func wanUnit() throws {
        let root = try decodeRoot()
        let wan = decodeSub(TPWanRaw.self, from: root, key: "network")
        let status = TPLinkAdapter.mapStatus(wan, nil)
        #expect(status.wanConnected)
        #expect(status.wanUploadBps == Int64(83) * 1024)
        #expect(status.wanDownloadBps == Int64(401) * 1024)
        #expect(status.wanProto == "dhcp")
    }

    @Test("WiFi 信息：SSID 解码 + 信道 + **密码字段被丢弃**")
    func wifiDecoding() throws {
        let root = try decodeRoot()
        let wireless = decodeSub(TPWirelessRaw.self, from: root, key: "wireless")
        let status = TPLinkAdapter.mapStatus(nil, wireless)
        let wifi = try #require(status.wifi)
        #expect(wifi.radios.count == 2)
        #expect(wifi.radios[0].band == .band2G4)
        #expect(wifi.radios[0].ssid == "Home-2G_Demo")
        #expect(wifi.radios[0].channel == 0)
        #expect(wifi.radios[1].band == .band5G)
        #expect(wifi.unifiedSSID == "Home-Demo")
        // TPWirelessRaw.BasicSet 根本没有 key 属性 —— 编译期即保证密码不进入模型
    }

    @Test("容错解码：单条坏数据跳过，不拖垮整表")
    func lenientHostDecoding() throws {
        let bad = """
        {"hosts_info":{"online_host":[
          {"host_info_0":{"mac":"aa-bb-cc-dd-ee-01","ip":"192.168.1.2","hostname":"good-1"}},
          {"host_info_1":{"ip":"192.168.1.3","hostname":"no-mac"}},
          {"host_info_2":{"mac":"aa-bb-cc-dd-ee-03","up_speed":123,"hostname":"numeric-speed"}}
        ]}}
        """
        let root = try JSONSerialization.jsonObject(with: Data(bad.utf8)) as! [String: Any]
        let wrapped = decodeSub(TPOnlineHostsRaw.self, from: root, key: "hosts_info")?.hostsInfo?.onlineHost
        let hosts = TPDecode.flattenHosts(wrapped)
        // 缺 mac 的条目、字段类型错误的条目都被跳过；仅 1 条好数据保留
        #expect(hosts.count == 1)
        #expect(MACAddress(hosts.first?.mac ?? "")?.raw == "aabbccddee01")
        #expect(hosts.allSatisfy { MACAddress($0.mac) != nil })
    }
}

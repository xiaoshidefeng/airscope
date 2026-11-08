import Foundation
import Testing
@testable import AirScopeKit

@Suite("DeviceRegistry")
struct DeviceRegistryTests {

    private func device(_ mac: String, name: String? = nil, online: Bool = true,
                        ip: String? = "192.168.1.2") -> NetworkDevice {
        NetworkDevice(
            mac: MACAddress(mac)!, ip: ip, hostname: name,
            connectionType: .wifiMain, wifiBand: .band5G, parentMAC: nil,
            uploadSpeed: 100, downloadSpeed: 200,
            isCurrentHost: false, isMeshNode: false, isBlocked: false, isOnline: online)
    }

    @Test("首见/最近在线与去重")
    func dedup() async {
        let registry = DeviceRegistry()
        let t0 = Date()
        _ = await registry.apply(onlineDevices: [device("aa:bb:cc:dd:ee:01", name: "phone")], at: t0)
        // 同一设备再来一轮（IP 变化）：合并而非新建
        _ = await registry.apply(onlineDevices: [device("AA-BB-CC-DD-EE-01", name: "phone", ip: "192.168.1.9")],
                                 at: t0.addingTimeInterval(5))
        let all = await registry.all()
        #expect(all.count == 1)
        #expect(all[0].device.ip == "192.168.1.9")
        #expect(all[0].firstSeen == t0)
        #expect(all[0].lastSeen == t0.addingTimeInterval(5))
    }

    @Test("离线宽限与在线标记")
    func offline() async {
        let registry = DeviceRegistry(offlineGrace: 60)
        let t0 = Date()
        _ = await registry.apply(onlineDevices: [device("aa:bb:cc:dd:ee:02")], at: t0)
        // 10 秒后设备消失 → 仍在宽限内视为在线
        _ = await registry.apply(onlineDevices: [], at: t0.addingTimeInterval(10))
        var all = await registry.all()
        #expect(all[0].device.isOnline)
        // 100 秒后仍缺席 → 离线
        _ = await registry.apply(onlineDevices: [], at: t0.addingTimeInterval(100))
        all = await registry.all()
        #expect(!all[0].device.isOnline)
    }

    @Test("别名优先且不被路由器主机名覆盖")
    func alias() async {
        let registry = DeviceRegistry()
        let mac = MACAddress("aa:bb:cc:dd:ee:03")!
        _ = await registry.apply(onlineDevices: [device("aa:bb:cc:dd:ee:03", name: "android-abc")])
        await registry.setAlias("爸爸的手机", for: mac)
        var all = await registry.all()
        #expect(all[0].displayName == "爸爸的手机")
        // 路由器侧主机名变化不影响别名
        _ = await registry.apply(onlineDevices: [device("aa:bb:cc:dd:ee:03", name: "new-hostname")])
        all = await registry.all()
        #expect(all[0].displayName == "爸爸的手机")
        #expect(all[0].device.hostname == "new-hostname")
    }

    @Test("匿名设备默认名（随机 MAC 尾号）")
    func anonymousName() async {
        let registry = DeviceRegistry()
        _ = await registry.apply(onlineDevices: [device("06:98:e0:0c:31:01", name: nil)])
        let all = await registry.all()
        #expect(all[0].displayName.hasPrefix("匿名设备"))
    }
}

@Suite("TrafficAccumulator")
struct TrafficAccumulatorTests {

    @Test("梯形积分")
    func integration() {
        var acc = TrafficAccumulator()
        let t0 = Date(timeIntervalSince1970: 1_000)
        acc.record(uploadBps: 100, downloadBps: 1_000, at: t0)
        acc.record(uploadBps: 200, downloadBps: 2_000, at: t0.addingTimeInterval(10))
        // 梯形：均值 × 时长
        #expect(acc.total.uploadBytes == ((100 + 200) / 2) * 10)
        #expect(acc.total.downloadBytes == ((1_000 + 2_000) / 2) * 10)
    }

    @Test("断流丢弃（间隔超过 gapLimit）")
    func gap() {
        var acc = TrafficAccumulator()
        let t0 = Date(timeIntervalSince1970: 1_000)
        acc.record(uploadBps: 100, downloadBps: 100, at: t0)
        // gapLimit=300（与 TrafficMath 共用）；间隔在限内正常积分
        acc.record(uploadBps: 100, downloadBps: 100, at: t0.addingTimeInterval(200))
        #expect(acc.total.uploadBytes == 100 * 200)
        acc.markGap()
        acc.record(uploadBps: 100, downloadBps: 100, at: t0.addingTimeInterval(200 + 400)) // >300s 丢弃
        #expect(acc.total.uploadBytes == 100 * 200)
    }

    @Test("负差保护")
    func negative() {
        var acc = TrafficAccumulator()
        let t0 = Date(timeIntervalSince1970: 1_000)
        acc.record(uploadBps: 5_000, downloadBps: 100, at: t0)
        acc.record(uploadBps: 0, downloadBps: 100, at: t0.addingTimeInterval(5))
        #expect(acc.total.uploadBytes == ((5_000 + 0) / 2) * 5) // 梯形可能为正但非负
        acc.markGap()
        acc.record(uploadBps: 0, downloadBps: 0, at: t0.addingTimeInterval(400))
        #expect(acc.total.uploadBytes >= 0)
    }

    @Test("SpeedHistory 环形容量")
    func history() {
        var h = SpeedHistory(capacity: 3)
        let t0 = Date()
        h.append(.init(at: t0, downBps: 1, upBps: 1))
        h.append(.init(at: t0.addingTimeInterval(1), downBps: 2, upBps: 2))
        h.append(.init(at: t0.addingTimeInterval(2), downBps: 3, upBps: 3))
        h.append(.init(at: t0.addingTimeInterval(3), downBps: 4, upBps: 4))
        #expect(h.all.count == 3)
        #expect(h.all.first?.downBps == 2)
        #expect(h.last?.downBps == 4)
    }
}

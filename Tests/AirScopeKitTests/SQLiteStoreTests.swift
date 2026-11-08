import Foundation
import Testing
@testable import AirScopeKit

@Suite("SQLiteStore 持久化")
struct SQLiteStoreTests {

    private func tempPath(_ name: String) throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("airscope-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name).path
    }

    private func record(_ mac: String, ip: String? = "192.168.1.2",
                        hostname: String? = "phone", alias: String? = nil,
                        kind: DeviceKind? = nil,
                        firstSeen: Date = Date(timeIntervalSince1970: 1000),
                        lastSeen: Date = Date(timeIntervalSince1970: 2000)) throws -> DeviceRegistry.Record {
        DeviceRegistry.Record(
            device: NetworkDevice(
                mac: try #require(MACAddress(mac)), ip: ip, hostname: hostname,
                connectionType: .wifiMain, wifiBand: .band5G, parentMAC: nil,
                uploadSpeed: 10, downloadSpeed: 20,
                isCurrentHost: false, isMeshNode: false, isBlocked: false, isOnline: true),
            firstSeen: firstSeen, lastSeen: lastSeen, alias: alias, kindOverride: kind)
    }

    @Test("设备档案 roundtrip：upsert → load 全字段一致")
    func upsertLoadRoundtrip() async throws {
        let store = try SQLiteStore(path: tempPath("devices.db"))
        let r1 = try record("aa:bb:cc:00:00:01", alias: "客厅电视", kind: .television)
        let r2 = try record("aa:bb:cc:00:00:02", ip: nil, hostname: nil)
        await store.upsertDevices([r1, r2])

        var loaded = await store.loadDevices()
        #expect(loaded.count == 2)
        loaded.sort { $0.device.mac.raw < $1.device.mac.raw }
        #expect(loaded[0].device.ip == "192.168.1.2")
        #expect(loaded[0].alias == "客厅电视")
        #expect(loaded[0].kindOverride == .television)
        #expect(loaded[0].firstSeen == r1.firstSeen)
        #expect(loaded[1].device.ip == nil)
        #expect(loaded[1].alias == nil)

        // 重复 upsert：更新而非新增（含 IP 变化）。
        // 注意契约：store 是 registry 的镜像，全量 upsert 原样覆盖全行——
        // registry 内存记录始终携带别名/类型（别名变更走 setAlias 单行写）。
        let r1b = try record("aa:bb:cc:00:00:01", ip: "192.168.1.9", alias: "客厅电视",
                             kind: .television,
                             firstSeen: Date(timeIntervalSince1970: 1000),
                             lastSeen: Date(timeIntervalSince1970: 3000))
        await store.upsertDevices([r1b])
        loaded = await store.loadDevices()
        #expect(loaded.count == 2)
        let again = loaded.first { $0.device.mac.raw == "aabbcc000001" }
        #expect(again?.device.ip == "192.168.1.9")
        #expect(again?.lastSeen == Date(timeIntervalSince1970: 3000))
        #expect(again?.alias == "客厅电视")
    }

    @Test("setAlias / setKind 即时落库并可读回")
    func aliasKindPersisted() async throws {
        let store = try SQLiteStore(path: tempPath("alias.db"))
        await store.upsertDevices([try record("aa:bb:cc:00:00:03")])
        let mac = try #require(MACAddress("aa:bb:cc:00:00:03"))

        await store.setAlias("爸爸的手机", for: mac)
        await store.setKind(.iot, for: mac)
        var loaded = await store.loadDevices()
        #expect(loaded[0].alias == "爸爸的手机")
        #expect(loaded[0].kindOverride == .iot)

        // 清除（nil）同样生效
        await store.setAlias(nil, for: mac)
        await store.setKind(nil, for: mac)
        loaded = await store.loadDevices()
        #expect(loaded[0].alias == nil)
        #expect(loaded[0].kindOverride == nil)
    }

    @Test("事件含单引号：绑定参数转义，原样存取（SQL 注入回归）")
    func eventWithQuotes() async throws {
        let store = try SQLiteStore(path: tempPath("events-quote.db"))
        let t0 = Date(timeIntervalSince1970: 5_000_000)
        let weirdKind = "it's 'broken' kind"
        let weirdPayload = "Robert'); DROP TABLE network_events;--"
        await store.appendEvent(kind: weirdKind, payload: weirdPayload, at: t0)
        await store.appendEvent(kind: "上线", payload: "normal", at: t0.addingTimeInterval(1))

        let all = await store.loadEvents(from: t0, to: t0.addingTimeInterval(10))
        #expect(all.count == 2)          // 表没被 DROP，两条都在
        #expect(all[0].kind == weirdKind)
        #expect(all[0].payload == weirdPayload)
        #expect(all[1].kind == "上线")

        // events 表结构未被注入破坏：还能继续写入
        await store.appendEvent(kind: "离线", payload: "after-injection", at: t0.addingTimeInterval(2))
        let more = await store.loadEvents(from: t0, to: t0.addingTimeInterval(10))
        #expect(more.count == 3)
    }

    @Test("prune：过期样本/事件被删，窗口内保留")
    func pruneDeletesOld() async throws {
        let store = try SQLiteStore(path: tempPath("prune.db"))
        let mac = try #require(MACAddress("aa:bb:cc:00:00:04"))
        let now = Date()
        let old = now.addingTimeInterval(-9 * 86_400)   // 9 天前（> 7 天保留）
        await store.appendTrafficSamples([
            (mac, old, 1, 1),
            (mac, now, 2, 2),
        ])
        await store.appendEvent(kind: "上线", payload: nil, at: old)
        await store.appendEvent(kind: "上线", payload: nil, at: now)

        await store.prune(retentionDays: 7, eventDays: 90)

        let kept = await store.loadSamples(mac: mac, from: now.addingTimeInterval(-3600))
        #expect(kept.count == 1)         // 只剩新样本
        let events = await store.loadEvents(from: now.addingTimeInterval(-3600))
        #expect(events.count == 1)
    }

    @Test("重开数据库：数据仍在（WAL 落盘）")
    func reopenPersists() async throws {
        let path = try tempPath("reopen.db")
        let store = try SQLiteStore(path: path)
        let mac = try #require(MACAddress("aa:bb:cc:00:00:05"))
        await store.upsertDevices([try record("aa:bb:cc:00:00:05")])
        await store.appendTrafficSamples([(mac, Date(timeIntervalSince1970: 7_000_000), 5, 6)])
        await store.appendEvent(kind: "上线", payload: "persist", at: Date(timeIntervalSince1970: 7_000_001))

        let reopened = try SQLiteStore(path: path)
        let devices = await reopened.loadDevices()
        #expect(devices.count == 1 && devices[0].device.ip == "192.168.1.2")
        let samples = await reopened.loadSamples(mac: mac, from: Date.distantPast)
        #expect(samples.count == 1)
        let events = await reopened.loadEvents(from: Date.distantPast)
        #expect(events.count == 1 && events[0].payload == "persist")
    }

    @Test("打不开的路径：抛 openFailed（并正确释放句柄）")
    func badPathThrows() {
        #expect(throws: SQLiteStore.StoreError.self) {
            _ = try SQLiteStore(path: "/nonexistent-airscope-dir-\(UUID().uuidString)/x.db")
        }
    }
}

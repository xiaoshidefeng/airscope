import Foundation
import Testing
@testable import AirScopeKit

@Suite("TrafficMath 与诊断查询")
struct TrafficMathTests {

    private func s(_ at: Date, _ up: Double, _ down: Double) -> (at: Date, up: Double, down: Double) {
        (at: at, up: up, down: down)
    }

    // MARK: 梯形积分

    @Test("积分：匀速 10 B/s × 3 点 × 10s = 200 字节")
    func integrateBasic() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let pts = [s(t0, 0, 10), s(t0.addingTimeInterval(10), 0, 10), s(t0.addingTimeInterval(20), 0, 10)]
        let r = TrafficMath.integrate(pts)
        #expect(abs(r.down - 200) < 0.001)
        #expect(r.up == 0)
    }

    @Test("积分：超过 gapLimit 的断流间隔不计入")
    func integrateGap() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let pts = [s(t0, 0, 10), s(t0.addingTimeInterval(10), 0, 10),
                   s(t0.addingTimeInterval(600), 0, 10), s(t0.addingTimeInterval(610), 0, 10)]
        let r = TrafficMath.integrate(pts)
        #expect(abs(r.down - 200) < 0.001)
    }

    // MARK: 小时分桶

    @Test("小时分桶：跨小时样本按中点归桶")
    func hourlyBuckets() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        // 10:59:50 → 11:00:10，中点 11:00:00 → 归 11 点桶
        let hourStart = cal.date(bySettingHour: 10, minute: 59, second: 50, of: Date())!
        let a = hourStart
        let b = hourStart.addingTimeInterval(20)
        let pts = [s(a, 0, 10), s(b, 0, 10)]
        let buckets = TrafficMath.hourlyTotals(pts, calendar: cal)
        #expect(buckets.count == 1)
        let expected = cal.dateInterval(of: .hour, for: b.addingTimeInterval(0))!.start
        #expect(buckets[0].hourStart == expected)
        #expect(abs(buckets[0].down - 200) < 0.001)
    }

    // MARK: WAN 可用性

    @Test("可用性：一次完整断连 + 窗口末未恢复的断连")
    func wanAvailability() {
        let start = Date(timeIntervalSince1970: 0)
        let end = start.addingTimeInterval(3600)
        let events: [(at: Date, kind: String)] = [
            (start.addingTimeInterval(600), "WAN 断开"),
            (start.addingTimeInterval(900), "WAN 恢复"),    // 断 300s
            (start.addingTimeInterval(2400), "WAN 断开"),   // 未恢复 → 到窗口末 1200s
        ]
        let r = TrafficMath.wanAvailability(events: events, downKind: "WAN 断开", upKind: "WAN 恢复",
                                            windowStart: start, windowEnd: end)
        #expect(r.outages == 2)
        #expect(abs(r.downSeconds - 1500) < 0.001)
        #expect(r.windowSeconds == 3600)
    }

    @Test("可用性：窗口外事件不计数；连续多条 down 只记最早")
    func wanAvailabilityEdge() {
        let start = Date(timeIntervalSince1970: 0)
        let end = start.addingTimeInterval(1800)
        let events: [(at: Date, kind: String)] = [
            (start.addingTimeInterval(-100), "WAN 断开"),            // 窗口外，忽略
            (start.addingTimeInterval(100), "WAN 断开"),
            (start.addingTimeInterval(200), "WAN 断开"),             // 连续 down，忽略
            (start.addingTimeInterval(400), "WAN 恢复"),             // 记 300s
        ]
        let r = TrafficMath.wanAvailability(events: events, downKind: "WAN 断开", upKind: "WAN 恢复",
                                            windowStart: start, windowEnd: end)
        #expect(r.outages == 1)
        #expect(abs(r.downSeconds - 300) < 0.001)
    }
}

@Suite("SQLiteStore 诊断查询")
struct StoreDiagnosticsTests {

    private func makeStore(name: String) throws -> SQLiteStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("airscope-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try SQLiteStore(path: dir.appendingPathComponent(name).path)
    }

    @Test("loadEvents：时间窗过滤与升序")
    func loadEvents() async throws {
        let store = try makeStore(name: "events.db")
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        store.appendEvent(kind: "上线", payload: "phone", at: t0)
        store.appendEvent(kind: "WAN 断开", payload: "WAN", at: t0.addingTimeInterval(10))
        store.appendEvent(kind: "WAN 恢复", payload: "WAN", at: t0.addingTimeInterval(70))
        store.appendEvent(kind: "离线", payload: "phone", at: t0.addingTimeInterval(100))
        // appendEvent 异步写，稍等落盘
        try await Task.sleep(for: .milliseconds(100))

        let all = await store.loadEvents(from: t0, to: t0.addingTimeInterval(200))
        #expect(all.count == 4)
        #expect(all[0].kind == "上线" && all[0].payload == "phone")
        #expect(all[3].kind == "离线")

        let narrow = await store.loadEvents(from: t0.addingTimeInterval(11), to: t0.addingTimeInterval(70))
        #expect(narrow.count == 1)
        #expect(narrow[0].kind == "WAN 恢复")
    }

    @Test("wanSamples：同一时间戳多设备求和")
    func wanSamples() async throws {
        let store = try makeStore(name: "wan.db")
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        let macA = try #require(MACAddress("aa:bb:cc:00:00:01"))
        let macB = try #require(MACAddress("aa:bb:cc:00:00:02"))
        store.appendTrafficSamples([
            (macA, t0, 100, 1_000),
            (macB, t0, 50, 2_000),
            (macA, t0.addingTimeInterval(3), 10, 20),
        ])
        try await Task.sleep(for: .milliseconds(100))

        let wan = await store.wanSamples(from: t0.addingTimeInterval(-1))
        #expect(wan.count == 2)
        #expect(wan[0].upBps == 150 && wan[0].downBps == 3_000)
        #expect(wan[1].upBps == 10 && wan[1].downBps == 20)

        let latest = await store.latestSampleDate()
        #expect(latest == t0.addingTimeInterval(3))
    }

    @Test("latestSampleDate：空库返回 nil")
    func latestEmpty() async throws {
        let store = try makeStore(name: "empty.db")
        let latest = await store.latestSampleDate()
        #expect(latest == nil)
    }
}

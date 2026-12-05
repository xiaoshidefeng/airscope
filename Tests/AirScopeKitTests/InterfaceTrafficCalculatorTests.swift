import Testing
import Foundation
@testable import AirScopeKit

/// 本机网卡 64 位计数器差分状态机（速率 / 会话累计 / 断流与计数器归零处理）。
@Suite("本机网卡流量差分")
struct InterfaceTrafficCalculatorTests {

    private func counters(_ iface: String = "en0", in: UInt64, out: UInt64) -> InterfaceByteCounters {
        InterfaceByteCounters(interfaceName: iface, inBytes: `in`, outBytes: out)
    }

    @Test("首轮无基线：速率 0，不积分")
    func firstIngest() {
        var calc = InterfaceTrafficCalculator()
        let sample = calc.ingest(counters(in: 1000, out: 500), at: Date(timeIntervalSince1970: 1000))
        #expect(sample.downBps == 0)
        #expect(sample.upBps == 0)
        #expect(sample.sessionDownBytes == 0)
    }

    @Test("匀速差分：60 秒内收发速率与累计")
    func steadyRate() {
        var calc = InterfaceTrafficCalculator()
        _ = calc.ingest(counters(in: 0, out: 0), at: Date(timeIntervalSince1970: 1000))
        let sample = calc.ingest(counters(in: 60_000, out: 30_000), at: Date(timeIntervalSince1970: 1060))
        #expect(sample.downBps == 1000)
        #expect(sample.upBps == 500)
        #expect(sample.sessionDownBytes == 60_000)
        #expect(sample.sessionUpBytes == 30_000)
    }

    @Test("持续累加会话累计")
    func sessionAccumulates() {
        var calc = InterfaceTrafficCalculator()
        _ = calc.ingest(counters(in: 0, out: 0), at: Date(timeIntervalSince1970: 0))
        _ = calc.ingest(counters(in: 1000, out: 500), at: Date(timeIntervalSince1970: 10))
        let third = calc.ingest(counters(in: 3000, out: 1500), at: Date(timeIntervalSince1970: 20))
        #expect(third.sessionDownBytes == 3000)
        #expect(third.sessionUpBytes == 1500)
    }

    @Test("超过断流阈值（休眠 > gapLimit）重设基线，不把休眠期流量爆冲成速率")
    func gapResetsBaseline() {
        var calc = InterfaceTrafficCalculator()
        _ = calc.ingest(counters(in: 0, out: 0), at: Date(timeIntervalSince1970: 0))
        // 超过 TrafficMath.gapLimit 的间隔（模拟 Mac 合盖睡眠）
        let sample = calc.ingest(counters(in: 500_000_000, out: 250_000_000), at: Date(timeIntervalSince1970: 10_000))
        #expect(sample.downBps == 0)
        #expect(sample.upBps == 0)
        // 累计也不计入休眠期暴量
        #expect(sample.sessionDownBytes == 0)
        // 后续正常差分重新工作
        let next = calc.ingest(counters(in: 500_060_000, out: 250_030_000), at: Date(timeIntervalSince1970: 10_060))
        #expect(next.downBps == 1000)
    }

    @Test("计数器归零（网卡重启/切换）按回绕防护处理，不产生负速率")
    func counterWrapProtection() {
        var calc = InterfaceTrafficCalculator()
        _ = calc.ingest(counters(in: 1_000_000, out: 500_000), at: Date(timeIntervalSince1970: 0))
        let sample = calc.ingest(counters(in: 1_000, out: 500), at: Date(timeIntervalSince1970: 10))
        #expect(sample.downBps == 0)
        #expect(sample.upBps == 0)
        #expect(sample.sessionDownBytes == 0) // 归零前的 1_000_000 未入差分（首轮）
    }

    @Test("接口切换（Wi-Fi → 有线）重置基线")
    func interfaceSwitch() {
        var calc = InterfaceTrafficCalculator()
        _ = calc.ingest(counters("en0", in: 1000, out: 500), at: Date(timeIntervalSince1970: 0))
        let sample = calc.ingest(counters("en5", in: 9000, out: 4500), at: Date(timeIntervalSince1970: 10))
        #expect(sample.downBps == 0)
        #expect(sample.interfaceName == "en5")
        // 切接口后 session 累计保留（同一台 Mac 的会话）
        let next = calc.ingest(counters("en5", in: 9020, out: 4510), at: Date(timeIntervalSince1970: 12))
        #expect(next.downBps == 10)
    }

    @Test("reset() 清空全部状态")
    func reset() {
        var calc = InterfaceTrafficCalculator()
        _ = calc.ingest(counters(in: 0, out: 0), at: Date(timeIntervalSince1970: 0))
        _ = calc.ingest(counters(in: 1000, out: 500), at: Date(timeIntervalSince1970: 10))
        calc.reset()
        let sample = calc.ingest(counters(in: 2000, out: 1000), at: Date(timeIntervalSince1970: 20))
        #expect(sample.downBps == 0) // 无基线
        #expect(sample.sessionDownBytes == 0)
    }

    @Test("真实系统读数：本机主接口可读取且单调")
    func realSystemRead() async throws {
        // 找默认路由接口对应的 en 接口；本测试依赖运行环境存在至少一个接口
        guard let counters = InterfaceTrafficSampler.readCounters(for: "en0") else {
            Issue.record("本机没有 en0 接口（CI/非 mac 环境可跳过）")
            return
        }
        #expect(counters.inBytes > 0 || counters.outBytes > 0)
        // 间隔 100ms 读两次，计数器单调不减
        try await Task.sleep(for: .milliseconds(100))
        let second = InterfaceTrafficSampler.readCounters(for: "en0")
        #expect(second != nil)
        #expect(second!.inBytes >= counters.inBytes)
        #expect(second!.outBytes >= counters.outBytes)
    }
}

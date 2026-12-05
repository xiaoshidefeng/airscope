import Foundation
import Darwin

/// 网卡 64 位原始累计计数器快照（来自内核 `sysctl NET_RT_IFLIST2`，避免 32 位 4GiB 溢出回绕）。
public struct InterfaceByteCounters: Equatable, Sendable {
    public var interfaceName: String
    public var inBytes: UInt64
    public var outBytes: UInt64
    public var inErrors: UInt64
    public var outErrors: UInt64

    public init(interfaceName: String,
                inBytes: UInt64,
                outBytes: UInt64,
                inErrors: UInt64 = 0,
                outErrors: UInt64 = 0) {
        self.interfaceName = interfaceName
        self.inBytes = inBytes
        self.outBytes = outBytes
        self.inErrors = inErrors
        self.outErrors = outErrors
    }
}

/// 单轮本机网卡流量观测结果（实时速率 + 本会话累计 + 接口错误计数）。
public struct LocalTrafficSample: Equatable, Sendable {
    public var at: Date
    public var interfaceName: String
    public var downBps: Int64
    public var upBps: Int64
    public var sessionDownBytes: Int64
    public var sessionUpBytes: Int64
    public var sessionErrors: UInt64

    public init(at: Date,
                interfaceName: String,
                downBps: Int64,
                upBps: Int64,
                sessionDownBytes: Int64,
                sessionUpBytes: Int64,
                sessionErrors: UInt64 = 0) {
        self.at = at
        self.interfaceName = interfaceName
        self.downBps = downBps
        self.upBps = upBps
        self.sessionDownBytes = sessionDownBytes
        self.sessionUpBytes = sessionUpBytes
        self.sessionErrors = sessionErrors
    }
}

/// 纯状态机：把单调递增的 64 位网卡计数器差分为实时速率（B/s）与本会话累计字节。
/// 正确处理网卡切换、休眠超长断流（> `TrafficMath.gapLimit`）和计数器归零。
public struct InterfaceTrafficCalculator: Sendable {
    private var lastCounters: InterfaceByteCounters?
    private var lastAt: Date?
    public private(set) var sessionDownBytes: Int64 = 0
    public private(set) var sessionUpBytes: Int64 = 0
    public private(set) var sessionErrors: UInt64 = 0

    public init() {}

    public mutating func reset() {
        lastCounters = nil
        lastAt = nil
        sessionDownBytes = 0
        sessionUpBytes = 0
        sessionErrors = 0
    }

    public mutating func ingest(_ counters: InterfaceByteCounters, at now: Date = Date()) -> LocalTrafficSample {
        defer {
            lastCounters = counters
            lastAt = now
        }
        guard let prev = lastCounters,
              let prevAt = lastAt,
              prev.interfaceName == counters.interfaceName else {
            return LocalTrafficSample(
                at: now,
                interfaceName: counters.interfaceName,
                downBps: 0,
                upBps: 0,
                sessionDownBytes: sessionDownBytes,
                sessionUpBytes: sessionUpBytes,
                sessionErrors: sessionErrors
            )
        }

        let dt = now.timeIntervalSince(prevAt)
        // 休眠或长时间断档：重设基线，避免把整段休眠期流量平摊或爆冲
        guard dt > 0, dt <= TrafficMath.gapLimit else {
            return LocalTrafficSample(
                at: now,
                interfaceName: counters.interfaceName,
                downBps: 0,
                upBps: 0,
                sessionDownBytes: sessionDownBytes,
                sessionUpBytes: sessionUpBytes,
                sessionErrors: sessionErrors
            )
        }

        let dIn = counters.inBytes >= prev.inBytes ? (counters.inBytes - prev.inBytes) : 0
        let dOut = counters.outBytes >= prev.outBytes ? (counters.outBytes - prev.outBytes) : 0
        let dInErr = counters.inErrors >= prev.inErrors ? (counters.inErrors - prev.inErrors) : 0
        let dOutErr = counters.outErrors >= prev.outErrors ? (counters.outErrors - prev.outErrors) : 0

        sessionDownBytes += Int64(clamping: dIn)
        sessionUpBytes += Int64(clamping: dOut)
        sessionErrors &+= (dInErr &+ dOutErr)

        let downBps = Int64((Double(dIn) / dt).rounded())
        let upBps = Int64((Double(dOut) / dt).rounded())

        return LocalTrafficSample(
            at: now,
            interfaceName: counters.interfaceName,
            downBps: max(0, downBps),
            upBps: max(0, upBps),
            sessionDownBytes: sessionDownBytes,
            sessionUpBytes: sessionUpBytes,
            sessionErrors: sessionErrors
        )
    }
}

/// 从 macOS 内核读取指定网络接口的 64 位收发计数器（只读，毫秒级）。
public enum InterfaceTrafficSampler {

    public static func readCounters(for interfaceName: String) -> InterfaceByteCounters? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &len, nil, 0) == 0, len > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, UInt32(mib.count), &buf, &len, nil, 0) == 0 else { return nil }

        var found: InterfaceByteCounters?
        buf.withUnsafeBytes { raw in
            var offset = 0
            while offset + 4 <= len {
                let msglen = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                let msgtype = raw.loadUnaligned(fromByteOffset: offset + 3, as: UInt8.self)
                guard msglen > 0, offset + msglen <= len else { break }
                if msgtype == UInt8(RTM_IFINFO2), msglen >= MemoryLayout<if_msghdr2>.size {
                    let hdr2 = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(hdr2.ifm_index), &nameBuf) != nil {
                        let nul = nameBuf.firstIndex(of: 0) ?? nameBuf.endIndex
                        let name = String(decoding: nameBuf[..<nul].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        if name == interfaceName {
                            found = InterfaceByteCounters(
                                interfaceName: name,
                                inBytes: hdr2.ifm_data.ifi_ibytes,
                                outBytes: hdr2.ifm_data.ifi_obytes,
                                inErrors: hdr2.ifm_data.ifi_ierrors,
                                outErrors: hdr2.ifm_data.ifi_oerrors
                            )
                            break
                        }
                    }
                }
                offset += msglen
            }
        }
        return found
    }
}

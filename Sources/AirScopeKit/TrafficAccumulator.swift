import Foundation

/// 速率 → 累计流量的积分器。
///
/// 路由器只提供实时速率（B/s），不提供累计计数器（api-catalog §F）。
/// 本类按采样间隔对速率做梯形积分，并处理：零样本、负差、断流（设备消失）、
/// 重连（重新开始积分）。输出仅供展示，语义为"AirScope 运行期间观测到的累计量"。
public struct TrafficAccumulator: Sendable {

    public struct Total: Sendable, Equatable {
        public var uploadBytes: Int64 = 0
        public var downloadBytes: Int64 = 0
    }

    private struct Sample {
        let at: Date
        let up: Int64
        let down: Int64
    }

    private var last: Sample?
    private var totals = Total()

    public init() {}

    /// 写入一次设备速率样本。设备重新出现（此前长时间缺失）时自动重置基线。
    public mutating func record(uploadBps: Int64, downloadBps: Int64, at now: Date = Date()) {
        if let prev = last {
            let dt = now.timeIntervalSince(prev.at)
            // 间隔异常（>gapLimit 或 <=0）视为断流，丢弃而非积分。
            // gapLimit 与 TrafficMath 共用唯一定义——两处积分口径必须一致。
            if dt > 0, dt <= TrafficMath.gapLimit {
                let up = Int64((Double(prev.up + uploadBps) / 2) * dt)
                let down = Int64((Double(prev.down + downloadBps) / 2) * dt)
                totals.uploadBytes += max(0, up)
                totals.downloadBytes += max(0, down)
            }
        }
        last = Sample(at: now, up: uploadBps, down: downloadBps)
    }

    /// 采样中断（设备离线）：结束当前积分段。
    public mutating func markGap(at now: Date = Date()) {
        last = nil
    }

    public var total: Total { totals }

    public mutating func reset() {
        last = nil
        totals = Total()
    }
}

/// 全局历史环形缓冲（图表用），线程安全由持有者保证。
public struct SpeedHistory: Sendable {
    public struct Point: Sendable {
        public let at: Date
        public let downBps: Double
        public let upBps: Double
        public init(at: Date, downBps: Double, upBps: Double) {
            self.at = at; self.downBps = downBps; self.upBps = upBps
        }
    }

    private var points: [Point] = []
    private let capacity: Int

    public init(capacity: Int = 600) { // 3s × 600 = 30 分钟
        self.capacity = capacity
    }

    public mutating func append(_ p: Point) {
        points.append(p)
        if points.count > capacity { points.removeFirst(points.count - capacity) }
    }

    public var all: [Point] { points }
    public var last: Point? { points.last }
}

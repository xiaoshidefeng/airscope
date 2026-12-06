import Foundation

/// 诊断/分析用的纯计算：积分、小时分桶、WAN 可用性统计。
/// 输入均为 SQLite 原始序列，输出仅供展示（语义为"AirScope 观测值"）。
public enum TrafficMath {

    /// 断流判定阈值（唯一定义）：相邻样本间隔超过该值视为断流，不计入积分。
    /// 轮询指数退避最长 60s，加网络抖动与一轮缺失的余量 → 300s。
    /// 实时积分器（TrafficAccumulator）与历史统计必须共用，否则两处数字对不上。
    public static let gapLimit: TimeInterval = 300

    /// 梯形积分：速率序列 → 字节数。超过 gapLimit 的间隔视为断流，不计入。
    public static func integrate(
        _ samples: [(at: Date, up: Double, down: Double)],
        gapLimit: TimeInterval = TrafficMath.gapLimit
    ) -> (up: Double, down: Double) {
        guard samples.count > 1 else { return (0, 0) }
        var up = 0.0, down = 0.0
        for i in 1..<samples.count {
            let dt = samples[i].at.timeIntervalSince(samples[i - 1].at)
            guard dt > 0, dt <= gapLimit else { continue }
            up += (samples[i].up + samples[i - 1].up) / 2 * dt
            down += (samples[i].down + samples[i - 1].down) / 2 * dt
        }
        return (up, down)
    }

    /// 实时会话积分的单步推进：上一采样时刻 → 当前速率 × 时间差。
    /// 首个样本（无前序时刻）、负间隔、超过 gapLimit 的间隔（睡眠/断连恢复）
    /// 都返回 nil——缺口不补不猜，与历史统计共用同一个断流判定。
    public static func stepBytes(from previousAt: Date?, to now: Date, rateBps: Double) -> Int64? {
        guard let previousAt else { return nil }
        let dt = now.timeIntervalSince(previousAt)
        guard dt > 0, dt <= gapLimit else { return nil }
        return Int64((rateBps * dt).rounded())
    }

    /// 按自然小时分桶积分 → 每小时字节数（升序）。跨小时的一对样本
    /// 以其中点所属小时归桶（近似，展示够用）。
    public static func hourlyTotals(
        _ samples: [(at: Date, up: Double, down: Double)],
        calendar: Calendar = .current
    ) -> [(hourStart: Date, up: Double, down: Double)] {
        guard samples.count > 1 else { return [] }
        var buckets: [Date: (up: Double, down: Double)] = [:]
        for i in 1..<samples.count {
            let dt = samples[i].at.timeIntervalSince(samples[i - 1].at)
            guard dt > 0, dt <= TrafficMath.gapLimit else { continue }
            let mid = samples[i - 1].at.addingTimeInterval(dt / 2)
            guard let hourStart = calendar.dateInterval(of: .hour, for: mid)?.start else { continue }
            let up = (samples[i].up + samples[i - 1].up) / 2 * dt
            let down = (samples[i].down + samples[i - 1].down) / 2 * dt
            buckets[hourStart, default: (0, 0)].up += up
            buckets[hourStart, default: (0, 0)].down += down
        }
        return buckets.keys.sorted().compactMap { h in
            guard let b = buckets[h] else { return nil }
            return (hourStart: h, up: b.up, down: b.down)
        }
    }

    /// WAN 可用性：事件序列 → 断连次数 / 累计断连时长 / 观测窗口秒数。
    /// 只统计窗口内出现的 down 事件；窗口开始前已断开的情形无法回溯（如实不报）。
    public static func wanAvailability(
        events: [(at: Date, kind: String)],
        downKind: String,
        upKind: String,
        windowStart: Date,
        windowEnd: Date
    ) -> (outages: Int, downSeconds: Double, windowSeconds: Double) {
        let windowSeconds = max(0, windowEnd.timeIntervalSince(windowStart))
        guard windowSeconds > 0 else { return (0, 0, 0) }
        var outages = 0
        var downSeconds = 0.0
        var openDown: Date?
        for (at, kind) in events where at >= windowStart && at <= windowEnd {
            if kind == downKind {
                if openDown == nil { openDown = at } // 连续多条 down 只记最早
            } else if kind == upKind, let start = openDown {
                downSeconds += max(0, at.timeIntervalSince(start))
                outages += 1
                openDown = nil
            }
        }
        if let start = openDown {
            downSeconds += max(0, windowEnd.timeIntervalSince(start))
            outages += 1
        }
        return (outages, downSeconds, windowSeconds)
    }
}

import Foundation
import AirScopeKit

/// 诊断/分析数据装配（DiagnosticsView 用，全部来自本地 SQLite 与内存状态）。
/// 从 AppModel 拆出：主模型只管轮询与导航，这里只做一次性报表查询。
extension AppModel {

    /// WAN 可用性报告。availability 为 nil 表示窗口内没有任何事件记录（无观测数据）。
    struct WanAvailabilityReport: Equatable {
        var windowHours: Double
        var outages: Int
        var downSeconds: Double
        var availability: Double?
    }

    struct HourlyTrafficBucket: Identifiable, Equatable {
        let hourStart: Date
        let downBytes: Int64
        let upBytes: Int64
        var id: Date { hourStart }
    }

    struct DiagnosticsData {
        var wan = WanAvailabilityReport(windowHours: 0, outages: 0, downSeconds: 0, availability: nil)
        var hourly: [HourlyTrafficBucket] = []
        var offlineCounts: [(name: String, count: Int)] = []
        var eventCount24h = 0
        var latestSample: Date?
    }

    /// 一次装配诊断页全部数据（单次刷新一条查询路径）。
    /// 可用性观测窗口取 max(24h, 最早事件时间)，避免"只运行了 1 小时却声称 24h 在线率"。
    func loadDiagnosticsData(hours: Int = 24) async -> DiagnosticsData {
        var data = DiagnosticsData()
        guard let store else { return data }
        let end = Date()
        let nominalStart = end.addingTimeInterval(-Double(hours) * 3600)
        let rawEvents = await store.loadEvents(from: nominalStart, to: end)
        // 旧库里的中文 kind 归一化到稳定键，统计口径统一
        let events = rawEvents.map {
            (at: $0.at, kind: AppEvent.Kind.normalized($0.kind), payload: $0.payload)
        }
        data.eventCount24h = events.count
        data.latestSample = await store.latestSampleDate()

        let windowStart = events.first.map { max(nominalStart, $0.at) } ?? nominalStart
        if !events.isEmpty {
            let r = TrafficMath.wanAvailability(
                events: events.map { (at: $0.at, kind: $0.kind) },
                downKind: AppEvent.Kind.wanDown.rawValue,
                upKind: AppEvent.Kind.wanUp.rawValue,
                windowStart: windowStart,
                windowEnd: end)
            let windowHours = r.windowSeconds / 3600
            data.wan = WanAvailabilityReport(
                windowHours: windowHours,
                outages: r.outages,
                downSeconds: r.downSeconds,
                availability: r.windowSeconds > 0 ? max(0, (1 - r.downSeconds / r.windowSeconds) * 100) : nil)
        } else {
            data.wan = WanAvailabilityReport(windowHours: 0, outages: 0, downSeconds: 0, availability: nil)
        }

        let wan = await store.wanSamples(from: nominalStart, to: end)
        data.hourly = TrafficMath.hourlyTotals(wan.map { (at: $0.at, up: $0.upBps, down: $0.downBps) })
            .map { HourlyTrafficBucket(hourStart: $0.hourStart,
                                       downBytes: Int64($0.down),
                                       upBytes: Int64($0.up)) }

        var counts: [String: Int] = [:]
        for e in events where e.kind == AppEvent.Kind.deviceOffline.rawValue {
            if let name = e.payload { counts[name, default: 0] += 1 }
        }
        data.offlineCounts = counts.map { (name: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
        return data
    }
}

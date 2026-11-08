import Foundation

/// 设备登记中心：跨数据源去重、别名、首见/最近在线、离线判定。
/// actor 隔离共享状态；持久化委托给 SQLiteStore（可选）。
public actor DeviceRegistry {

    public struct Record: Sendable, Identifiable, Equatable {
        public var device: NetworkDevice
        public var firstSeen: Date
        public var lastSeen: Date
        public var alias: String?           // 用户自定义名（优先展示，永不被覆盖）
        public var kindOverride: DeviceKind?
        public var id: String { device.mac.raw }
        public var displayName: String {
            alias ?? device.hostname?.nonEmpty ?? defaultName
        }
        public var defaultName: String {
            if device.isCurrentHost { return "本机" }
            if let h = device.hostname?.nonEmpty { return h }
            return device.mac.isRandomized ? "匿名设备 (\(device.mac.display.suffix(5)))" : "未知设备"
        }
    }

    /// 离线宽限：最后一次在线后经过该时长才标记 PossiblyOffline。
    public let offlineGrace: TimeInterval

    private var records: [String: Record] = [:]
    private let store: SQLiteStore?
    /// 全量档案落库节流：lastSeen 每轮都变，全表 upsert 无需每轮执行。
    private let storeUpsertInterval: TimeInterval = 60
    private var lastUpsertAt: Date = .distantPast

    public init(offlineGrace: TimeInterval = 90, store: SQLiteStore? = nil) {
        self.offlineGrace = offlineGrace
        self.store = store
    }

    /// 用一轮在线快照更新登记。返回合并后的全量记录（含历史离线设备）。
    @discardableResult
    public func apply(onlineDevices: [NetworkDevice], at now: Date = Date()) async -> [Record] {
        var appeared = Set<String>()
        for var device in onlineDevices {
            let key = device.mac.raw
            appeared.insert(key)
            let previous = records[key]
            device.isOnline = true
            if var record = previous {
                record.device = merge(previous: record.device, incoming: device)
                record.lastSeen = now
                records[key] = record
            } else {
                records[key] = Record(device: device, firstSeen: now, lastSeen: now,
                                      alias: nil, kindOverride: nil)
            }
        }
        // 未出现在本轮在线表的历史设备 → 按宽限判定离线
        for key in records.keys where !appeared.contains(key) {
            if records[key]!.device.isOnline {
                records[key]!.device.isOnline = (now.timeIntervalSince(records[key]!.lastSeen) < offlineGrace)
            }
        }
        // 全量 upsert 节流；await 有序写入，别名/类型变更（单行即时写）不会被整表写回滚覆盖
        if now.timeIntervalSince(lastUpsertAt) >= storeUpsertInterval {
            lastUpsertAt = now
            await store?.upsertDevices(Array(records.values))
        }
        return all()
    }

    /// 合并策略：路由器在线数据权威；保留历史补充信息；**别名/类型覆盖不在此处触碰**。
    private func merge(previous: NetworkDevice, incoming: NetworkDevice) -> NetworkDevice {
        var d = incoming
        if d.ip == nil { d.ip = previous.ip }
        if d.hostname == nil || d.hostname?.isEmpty == true { d.hostname = previous.hostname }
        if d.parentMAC == nil { d.parentMAC = previous.parentMAC }
        return d
    }

    // MARK: - 别名与类型

    public func setAlias(_ alias: String?, for mac: MACAddress) async {
        guard var record = records[mac.raw] else { return }
        record.alias = alias?.nonEmpty
        records[mac.raw] = record
        await store?.setAlias(record.alias, for: mac)
    }

    public func setKind(_ kind: DeviceKind?, for mac: MACAddress) async {
        guard var record = records[mac.raw] else { return }
        record.kindOverride = kind
        records[mac.raw] = record
        await store?.setKind(kind, for: mac)
    }

    public func all() -> [Record] {
        Array(records.values).sorted {
            ($0.device.isOnline ? 0 : 1, $0.displayName) < ($1.device.isOnline ? 0 : 1, $1.displayName)
        }
    }

    public func record(for mac: MACAddress) -> Record? { records[mac.raw] }

    public var onlineCount: Int { records.values.filter(\.device.isOnline).count }

    /// 从持久层恢复（应用启动时）。
    public func restore() async {
        guard let store else { return }
        let saved = await store.loadDevices()
        for var r in saved {
            r.device.isOnline = false // 启动时一律先视为离线，等首轮快照确认
            records[r.device.mac.raw] = r
        }
    }
}

public extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

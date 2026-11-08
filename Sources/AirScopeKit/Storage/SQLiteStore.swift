import Foundation
import SQLite3

/// SQLITE_TRANSIENT 在 Swift SQLite3 模块中未导出（C 宏），手动补齐。
private let SQLITE_TRANSIENT = unsafeBitCast(OpaquePointer(bitPattern: -1),
                                             to: sqlite3_destructor_type.self)

/// SQLite 持久层：设备档案、别名、流量样本、网络事件。
/// 密码/token 永不入库（Spec §8/§9）。
public final class SQLiteStore: @unchecked Sendable {

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.airscope.sqlite")
    private let path: String

    public init(path: String) throws {
        self.path = path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
            throw StoreError.openFailed(String(cString: sqlite3_errmsg(db)))
        }
        try exec("PRAGMA journal_mode=WAL")
        try exec("PRAGMA synchronous=NORMAL")
        try migrate()
    }

    deinit { if db != nil { sqlite3_close(db) } }

    public enum StoreError: Error, CustomStringConvertible {
        case openFailed(String)
        case execFailed(String)
        public var description: String {
            switch self {
            case .openFailed(let m): return "数据库打开失败: \(m)"
            case .execFailed(let m): return "SQL 执行失败: \(m)"
            }
        }
    }

    // MARK: - 迁移

    private func migrate() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS devices (
            mac TEXT PRIMARY KEY,
            first_seen REAL NOT NULL,
            last_seen REAL NOT NULL,
            alias TEXT,
            kind_override TEXT,
            last_ip TEXT,
            last_hostname TEXT
        );
        """)
        try exec("""
        CREATE TABLE IF NOT EXISTS traffic_samples (
            mac TEXT NOT NULL,
            ts REAL NOT NULL,
            up_bps REAL NOT NULL,
            down_bps REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_samples_mac_ts ON traffic_samples(mac, ts);
        """)
        try exec("""
        CREATE TABLE IF NOT EXISTS network_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ts REAL NOT NULL,
            kind TEXT NOT NULL,
            payload TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_events_ts ON network_events(ts);
        """)
    }

    // MARK: - 设备

    public func upsertDevices(_ records: [DeviceRegistry.Record]) {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO devices (mac, first_seen, last_seen, alias, kind_override, last_ip, last_hostname)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
            ON CONFLICT(mac) DO UPDATE SET
                last_seen=?3, alias=?4, kind_override=?5, last_ip=?6, last_hostname=?7;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            for r in records {
                sqlite3_bind_text(stmt, 1, r.device.mac.raw, -1, SQLITE_TRANSIENT)
                sqlite3_bind_double(stmt, 2, r.firstSeen.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 3, r.lastSeen.timeIntervalSince1970)
                if let a = r.alias { sqlite3_bind_text(stmt, 4, a, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 4) }
                if let k = r.kindOverride?.rawValue { sqlite3_bind_text(stmt, 5, k, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 5) }
                if let ip = r.device.ip { sqlite3_bind_text(stmt, 6, ip, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 6) }
                if let h = r.device.hostname { sqlite3_bind_text(stmt, 7, h, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 7) }
                sqlite3_step(stmt)
                sqlite3_reset(stmt)
            }
        }
    }

    public func loadDevices() async -> [DeviceRegistry.Record] {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self else { cont.resume(returning: []); return }
                var out: [DeviceRegistry.Record] = []
                var stmt: OpaquePointer?
                let sql = "SELECT mac, first_seen, last_seen, alias, kind_override, last_ip, last_hostname FROM devices;"
                guard sqlite3_prepare_v2(self.db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    cont.resume(returning: []); return
                }
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let mac = MACAddress(String(cString: sqlite3_column_text(stmt, 0))) else { continue }
                    var device = NetworkDevice(
                        mac: mac, ip: nil, hostname: nil, connectionType: .unknown,
                        wifiBand: nil, parentMAC: nil, uploadSpeed: nil, downloadSpeed: nil,
                        isCurrentHost: false, isMeshNode: false, isBlocked: false, isOnline: false)
                    if sqlite3_column_type(stmt, 5) != SQLITE_NULL { device.ip = String(cString: sqlite3_column_text(stmt, 5)) }
                    if sqlite3_column_type(stmt, 6) != SQLITE_NULL { device.hostname = String(cString: sqlite3_column_text(stmt, 6)) }
                    let alias = sqlite3_column_type(stmt, 3) == SQLITE_NULL
                        ? nil : String(cString: sqlite3_column_text(stmt, 3))
                    let kindRaw = sqlite3_column_type(stmt, 4) == SQLITE_NULL
                        ? nil : String(cString: sqlite3_column_text(stmt, 4))
                    out.append(DeviceRegistry.Record(
                        device: device,
                        firstSeen: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                        lastSeen: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                        alias: alias,
                        kindOverride: kindRaw.flatMap(DeviceKind.init(rawValue:))))
                }
                cont.resume(returning: out)
            }
        }
    }

    public func setAlias(_ alias: String?, for mac: MACAddress) {
        execAsync("UPDATE devices SET alias=\(literal(alias)) WHERE mac='\(mac.raw)';")
    }

    public func setKind(_ kind: DeviceKind?, for mac: MACAddress) {
        execAsync("UPDATE devices SET kind_override=\(literal(kind?.rawValue)) WHERE mac='\(mac.raw)';")
    }

    // MARK: - 流量样本

    public func appendTrafficSamples(_ samples: [(mac: MACAddress, at: Date, upBps: Double, downBps: Double)]) {
        guard !samples.isEmpty else { return }
        queue.sync {
            var stmt: OpaquePointer?
            let sql = "INSERT INTO traffic_samples (mac, ts, up_bps, down_bps) VALUES (?1,?2,?3,?4);"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            for s in samples {
                sqlite3_bind_text(stmt, 1, s.mac.raw, -1, SQLITE_TRANSIENT)
                sqlite3_bind_double(stmt, 2, s.at.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 3, s.upBps)
                sqlite3_bind_double(stmt, 4, s.downBps)
                sqlite3_step(stmt)
                sqlite3_reset(stmt)
            }
        }
    }

    // MARK: - 事件

    public func appendEvent(kind: String, payload: String? = nil, at now: Date = Date()) {
        execAsync("INSERT INTO network_events (ts, kind, payload) VALUES (\(now.timeIntervalSince1970), '\(kind)', \(literal(payload)));")
    }

    /// 数据保留策略（Spec §8）：原始样本 7 天，事件 90 天。
    public func prune(retentionDays: Int = 7, eventDays: Int = 90) {
        let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400).timeIntervalSince1970
        let evCutoff = Date().addingTimeInterval(-Double(eventDays) * 86_400).timeIntervalSince1970
        execAsync("DELETE FROM traffic_samples WHERE ts < \(cutoff);")
        execAsync("DELETE FROM network_events WHERE ts < \(evCutoff);")
    }

    // MARK: - 基础

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw StoreError.execFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func execAsync(_ sql: String) {
        queue.async { [weak self] in try? self?.exec(sql) }
    }

    /// SQL 字面量转义（仅用于内部受控值）。
    private func literal(_ s: String?) -> String {
        guard let s else { return "NULL" }
        return "'\(s.replacingOccurrences(of: "'", with: "''"))'"
    }

    /// 默认库位置：~/Library/Application Support/AirScope/store.db
    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("AirScope", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("store.db")
    }
}

import Foundation
import SQLite3

/// SQLITE_TRANSIENT 在 Swift SQLite3 模块中未导出（C 宏），手动补齐。
private let SQLITE_TRANSIENT = unsafeBitCast(OpaquePointer(bitPattern: -1),
                                             to: sqlite3_destructor_type.self)

/// SQLite 持久层：设备档案、别名、流量样本、网络事件。
/// 密码/token 永不入库（Spec §8/§9）。
/// 全部 SQL 走 prepared statement + 绑定参数；批量写包事务；写路径异步（不阻塞调用线程）。
public final class SQLiteStore: @unchecked Sendable {

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.airscope.sqlite")
    private let path: String

    public init(path: String) throws {
        self.path = path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            sqlite3_close(db) // 打开失败也可能已分配句柄
            throw StoreError.openFailed(msg)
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
        // ts 前导索引：prune 的 DELETE、wanSamples 的 GROUP BY、MAX(ts) 都靠它避免全表扫描
        try exec("""
        CREATE INDEX IF NOT EXISTS idx_samples_ts ON traffic_samples(ts);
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

    public func upsertDevices(_ records: [DeviceRegistry.Record]) async {
        guard !records.isEmpty else { return }
        await enqueue { s in s.upsertDevicesLocked(records) }
    }

    private func upsertDevicesLocked(_ records: [DeviceRegistry.Record]) {
        execBatch("""
        INSERT INTO devices (mac, first_seen, last_seen, alias, kind_override, last_ip, last_hostname)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
        ON CONFLICT(mac) DO UPDATE SET
            last_seen=?3, alias=?4, kind_override=?5, last_ip=?6, last_hostname=?7;
        """, count: records.count) { stmt, i in
            let r = records[i]
            sqlite3_bind_text(stmt, 1, r.device.mac.raw, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 2, r.firstSeen.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 3, r.lastSeen.timeIntervalSince1970)
            if let a = r.alias { sqlite3_bind_text(stmt, 4, a, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 4) }
            if let k = r.kindOverride?.rawValue { sqlite3_bind_text(stmt, 5, k, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 5) }
            if let ip = r.device.ip { sqlite3_bind_text(stmt, 6, ip, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 6) }
            if let h = r.device.hostname { sqlite3_bind_text(stmt, 7, h, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 7) }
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
                    self.logDBError("prepare", sql)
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

    public func setAlias(_ alias: String?, for mac: MACAddress) async {
        await enqueue { s in
            s.execBound("UPDATE devices SET alias=?1 WHERE mac=?2;") { stmt in
                if let alias { sqlite3_bind_text(stmt, 1, alias, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 1) }
                sqlite3_bind_text(stmt, 2, mac.raw, -1, SQLITE_TRANSIENT)
            }
        }
    }

    public func setKind(_ kind: DeviceKind?, for mac: MACAddress) async {
        await enqueue { s in
            s.execBound("UPDATE devices SET kind_override=?1 WHERE mac=?2;") { stmt in
                if let kind { sqlite3_bind_text(stmt, 1, kind.rawValue, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 1) }
                sqlite3_bind_text(stmt, 2, mac.raw, -1, SQLITE_TRANSIENT)
            }
        }
    }

    // MARK: - 流量样本

    public func appendTrafficSamples(_ samples: [(mac: MACAddress, at: Date, upBps: Double, downBps: Double)]) async {
        guard !samples.isEmpty else { return }
        await enqueue { s in s.appendTrafficSamplesLocked(samples) }
    }

    private func appendTrafficSamplesLocked(_ samples: [(mac: MACAddress, at: Date, upBps: Double, downBps: Double)]) {
        execBatch("INSERT INTO traffic_samples (mac, ts, up_bps, down_bps) VALUES (?1,?2,?3,?4);",
                  count: samples.count) { stmt, i in
            let s = samples[i]
            sqlite3_bind_text(stmt, 1, s.mac.raw, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 2, s.at.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 3, s.upBps)
            sqlite3_bind_double(stmt, 4, s.downBps)
        }
    }

    /// 查询某设备自 from 起（可选截止）的速率采样，按时间升序。
    public func loadSamples(mac: MACAddress, from: Date,
                            to: Date = Date.distantFuture) async -> [(at: Date, upBps: Double, downBps: Double)] {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self else { cont.resume(returning: []); return }
                var stmt: OpaquePointer?
                let sql = """
                SELECT ts, up_bps, down_bps FROM traffic_samples
                WHERE mac = ?1 AND ts >= ?2 AND ts <= ?3 ORDER BY ts ASC;
                """
                guard sqlite3_prepare_v2(self.db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    self.logDBError("prepare", sql)
                    cont.resume(returning: []); return
                }
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_text(stmt, 1, mac.raw, -1, SQLITE_TRANSIENT)
                sqlite3_bind_double(stmt, 2, from.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 3, to.timeIntervalSince1970)
                var out: [(at: Date, upBps: Double, downBps: Double)] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    out.append((at: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)),
                                upBps: sqlite3_column_double(stmt, 1),
                                downBps: sqlite3_column_double(stmt, 2)))
                }
                cont.resume(returning: out)
            }
        }
    }

    // MARK: - 事件

    public func appendEvent(kind: String, payload: String? = nil, at now: Date = Date()) async {
        await enqueue { s in
            s.execBound("INSERT INTO network_events (ts, kind, payload) VALUES (?1, ?2, ?3);") { stmt in
                sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
                sqlite3_bind_text(stmt, 2, kind, -1, SQLITE_TRANSIENT)
                if let payload { sqlite3_bind_text(stmt, 3, payload, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 3) }
            }
        }
    }

    /// 查询时间窗内的事件（诊断统计用），按时间升序。
    public func loadEvents(from: Date,
                           to: Date = Date.distantFuture) async -> [(at: Date, kind: String, payload: String?)] {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self else { cont.resume(returning: []); return }
                var stmt: OpaquePointer?
                let sql = """
                SELECT ts, kind, payload FROM network_events
                WHERE ts >= ?1 AND ts <= ?2 ORDER BY ts ASC;
                """
                guard sqlite3_prepare_v2(self.db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    self.logDBError("prepare", sql)
                    cont.resume(returning: []); return
                }
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_double(stmt, 1, from.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, to.timeIntervalSince1970)
                var out: [(at: Date, kind: String, payload: String?)] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    out.append((at: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)),
                                kind: String(cString: sqlite3_column_text(stmt, 1)),
                                payload: sqlite3_column_type(stmt, 2) == SQLITE_NULL
                                    ? nil : String(cString: sqlite3_column_text(stmt, 2))))
                }
                cont.resume(returning: out)
            }
        }
    }

    /// 数据保留策略（Spec §8）：原始样本 7 天，事件 90 天。
    /// 调用方应节流（建议每小时一次）；ts 前导索引已就位。
    public func prune(retentionDays: Int = 7, eventDays: Int = 90) async {
        await enqueue { s in
            let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400).timeIntervalSince1970
            let evCutoff = Date().addingTimeInterval(-Double(eventDays) * 86_400).timeIntervalSince1970
            s.execBound("DELETE FROM traffic_samples WHERE ts < ?1;") { sqlite3_bind_double($0, 1, cutoff) }
            s.execBound("DELETE FROM network_events WHERE ts < ?1;") { sqlite3_bind_double($0, 1, evCutoff) }
        }
    }

    /// 全设备样本按时间戳聚合（同一轮快照共享同一 ts）→ 近似 WAN 速率序列，升序。
    public func wanSamples(from: Date,
                           to: Date = Date.distantFuture) async -> [(at: Date, upBps: Double, downBps: Double)] {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self else { cont.resume(returning: []); return }
                var stmt: OpaquePointer?
                let sql = """
                SELECT ts, SUM(up_bps), SUM(down_bps) FROM traffic_samples
                WHERE ts >= ?1 AND ts <= ?2 GROUP BY ts ORDER BY ts ASC;
                """
                guard sqlite3_prepare_v2(self.db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    self.logDBError("prepare", sql)
                    cont.resume(returning: []); return
                }
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_double(stmt, 1, from.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, to.timeIntervalSince1970)
                var out: [(at: Date, upBps: Double, downBps: Double)] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    out.append((at: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)),
                                upBps: sqlite3_column_double(stmt, 1),
                                downBps: sqlite3_column_double(stmt, 2)))
                }
                cont.resume(returning: out)
            }
        }
    }

    /// 最近一条样本的时间（采样新鲜度自检用）；无样本返回 nil。
    public func latestSampleDate() async -> Date? {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self else { cont.resume(returning: nil); return }
                var stmt: OpaquePointer?
                let sql = "SELECT MAX(ts) FROM traffic_samples;"
                guard sqlite3_prepare_v2(self.db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    self.logDBError("prepare", sql)
                    cont.resume(returning: nil); return
                }
                defer { sqlite3_finalize(stmt) }
                if sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL {
                    cont.resume(returning: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)))
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - 基础

    /// 把一段 DB 工作派发到串行队列并等待完成（写入路径统一入口）。
    private func enqueue(_ work: @escaping @Sendable (SQLiteStore) -> Void) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [weak self] in
                guard let self else { cont.resume(); return }
                work(self)
                cont.resume()
            }
        }
    }

    /// 单条绑定 SQL（调用方须已在 queue 上）。
    private func execBound(_ sql: String, bind: (OpaquePointer) -> Void) {
        var holder: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &holder, nil) == SQLITE_OK, let stmt = holder else {
            logDBError("prepare", sql); return
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            logDBError("step", sql); return
        }
    }

    /// 事务内对同一语句循环绑定执行（批量写）。任一行失败回滚整批。
    private func execBatch(_ sql: String, count: Int, bind: (OpaquePointer, Int) -> Void) {
        guard count > 0 else { return }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
            logDBError("BEGIN", sql); return
        }
        var ok = true
        var holder: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &holder, nil) == SQLITE_OK, let stmt = holder else {
            logDBError("批量 prepare", sql)
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            return
        }
        defer { sqlite3_finalize(stmt) }
        for i in 0..<count {
            bind(stmt, i)
            if sqlite3_step(stmt) == SQLITE_DONE {
                sqlite3_reset(stmt)
            } else {
                logDBError("批量 step", sql)
                ok = false
                break
            }
        }
        if sqlite3_exec(db, ok ? "COMMIT" : "ROLLBACK", nil, nil, nil) != SQLITE_OK {
            logDBError(ok ? "COMMIT" : "ROLLBACK", sql)
        }
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw StoreError.execFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func logDBError(_ what: String, _ sql: String? = nil) {
        let msg = String(cString: sqlite3_errmsg(db))
        if let sql {
            NSLog("AirScope DB: %@ 失败: %@ | SQL: %@", what, msg, sql)
        } else {
            NSLog("AirScope DB: %@ 失败: %@", what, msg)
        }
    }

    /// 默认库位置：~/Library/Application Support/AirScope/store.db
    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("AirScope", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("store.db")
    }
}

import Foundation
import AppKit
import SwiftUI
import AirScopeKit

/// 连接状态机。
enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case failed(String)

    var label: String {
        switch self {
        case .disconnected: "未连接"
        case .connecting: "连接中…"
        case .connected: "已连接"
        case .reconnecting(let n): "重连中（第 \(n) 次）…"
        case .failed(let m): "失败：\(m)"
        }
    }

    var isLive: Bool { self == .connected }
}

/// 应用事件（新设备/离线/WAN 变化）。deviceMAC 用于点击跳转到设备详情。
struct AppEvent: Identifiable, Equatable {
    let id = UUID()
    let at: Date
    let kind: Kind
    let deviceName: String
    let deviceMAC: String?

    enum Kind: String {
        case deviceOnline
        case deviceOffline
        case wanDown
        case wanUp
        case routerError

        /// 中文显示名。rawValue 是稳定存储键（SQLite/历史数据），改名或本地化都会损坏历史。
        var label: String {
            switch self {
            case .deviceOnline: "上线"
            case .deviceOffline: "离线"
            case .wanDown: "WAN 断开"
            case .wanUp: "WAN 恢复"
            case .routerError: "连接异常"
            }
        }

        /// 归一化历史数据：早期版本曾以中文文案入库，读到时映射到稳定键。
        static func normalized(_ stored: String) -> String {
            switch stored {
            case "上线": Kind.deviceOnline.rawValue
            case "离线": Kind.deviceOffline.rawValue
            case "WAN 断开": Kind.wanDown.rawValue
            case "WAN 恢复": Kind.wanUp.rawValue
            case "连接异常": Kind.routerError.rawValue
            default: stored
            }
        }
    }

    var icon: String {
        switch kind {
        case .deviceOnline: "arrow.up.circle.fill"
        case .deviceOffline: "arrow.down.circle.fill"
        case .wanDown: "wifi.exclamationmark"
        case .wanUp: "wifi"
        case .routerError: "exclamationmark.triangle.fill"
        }
    }

    /// 是否可以点击跳转到某台设备。
    var isDeviceEvent: Bool { deviceMAC != nil }
}

/// 主状态模型：轮询循环 + 登记中心 + 图表历史。
@MainActor
@Observable
final class AppModel {

    // MARK: 对 UI 发布的状态

    private(set) var devices: [DeviceRegistry.Record] = []
    private(set) var routerInfo: RouterInfo?
    private(set) var status = RouterStatus()
    private(set) var connectionState: ConnectionState = .disconnected
    private(set) var events: [AppEvent] = []
    private(set) var wanHistory = SpeedHistory()
    private(set) var lastSync: Date?
    /// 最近一轮轮询的原始错误（连接卡片展示用；成功后清空）。
    private(set) var lastPollError: String?
    /// 每台设备会话内累计流量（display 用）。
    private(set) var deviceTotals: [String: TrafficAccumulator.Total] = [:]

    // MARK: 导航动线（全局共享：侧栏 / 概览 / 流量 / Wi-Fi / 事件 / 菜单栏都能下钻）

    /// 主窗口当前页面；nil 视为概览。进入诊断页才启动延迟探测（不白打 HTTP）。
    var page: AppPage? {
        didSet { updateLatencyProbe() }
    }
    /// 设备页当前选中的设备 MAC。
    var selectedDeviceMAC: String?

    /// 跳转到某个页面（卡片右上角"查看全部"等出口）。
    func show(_ page: AppPage) { self.page = page }

    /// 下钻到某台设备详情。所有入口（事件行、排行榜、Wi-Fi 客户端、菜单栏）共用。
    func openDevice(_ mac: String) {
        selectedDeviceMAC = mac
        page = .devices
    }

    // MARK: 配置（Settings 绑定）

    var useMock = UserDefaults.standard.bool(forKey: "useMock")
    var pollInterval: Double = UserDefaults.standard.object(forKey: "pollInterval") as? Double ?? 3.0

    // MARK: 内部

    private var adapter: (any RouterAdapter)?
    private var pollTask: Task<Void, Never>?
    /// 轮询代际：restart() 换代后，旧循环里已在途的一轮结果直接作废，
    /// 不再写状态/推事件（避免与新循环交错产生重复事件）。
    private var pollEpoch = 0
    /// App Nap 防护令牌（beginActivity 返回值）。
    private var activityToken: NSObjectProtocol?
    private var wakeObserver: (any NSObjectProtocol)?
    private let store: SQLiteStore?
    private let registry: DeviceRegistry
    private var accumulators: [String: TrafficAccumulator] = [:]
    private var lastOnlineMACs: Set<String> = []
    private var lastWanUp = true
    private var sampleBatch: [(mac: MACAddress, at: Date, upBps: Double, downBps: Double)] = []
    /// 上次 prune 时间（节流：每小时最多一次）。
    private var lastPruneAt: Date = .distantPast
    /// UI 验收钩子：>0 时在首批设备出现后自动 openDevice 第 n 台在线设备。
    private var autoOpenDeviceIndex: Int?

    /// 管理口延迟探测（诊断页用）。
    let latency = LatencyProbe()

    init() {
        let s = try? SQLiteStore(path: SQLiteStore.defaultURL().path)
        store = s
        registry = DeviceRegistry(offlineGrace: 90, store: s)
        // 开发便利（UI 验收）：-page <name> 启动直达某页；
        // -openDevice <n> 在首批设备出现后自动下钻第 n 台在线设备（与点击同一代码路径）。
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "-page"), i + 1 < args.count,
           let p = AppPage(rawValue: args[i + 1]) {
            page = p
        }
        if let i = args.firstIndex(of: "-openDevice"), i + 1 < args.count,
           let n = Int(args[i + 1]) {
            autoOpenDeviceIndex = n
        }
    }

    // MARK: 单例（App/菜单栏/设置共享同一轮询）

    static let shared = AppModel()

    // MARK: 生命周期

    func start() {
        guard pollTask == nil else { return }
        beginActivity()
        observeWakeIfNeeded()
        rebuildAdapter()
        // 从 SQLite 恢复历史设备档案（首见时间/别名）
        Task {
            await registry.restore()
            let restored = await registry.all()
            if devices != restored { devices = restored }
        }
        pollTask = newPollTask()
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        latency.stop()
        endActivity()
    }

    /// Settings 变更后重建适配器并立即重连。
    func restart() {
        pollTask?.cancel()
        connectionState = .disconnected
        adapter = nil
        rebuildAdapter()
        pollTask = newPollTask()
    }

    private func newPollTask() -> Task<Void, Never> {
        pollEpoch += 1
        let epoch = pollEpoch
        return Task { await pollLoop(epoch: epoch) }
    }

    /// 防 App Nap：LSUIElement 应用窗口全关时是典型的 App Nap 对象，
    /// 不声明用户活动的话轮询节奏会被系统悄悄拉长，采样出现大空洞。
    private func beginActivity() {
        guard activityToken == nil else { return }
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: .userInitiated, reason: "AirScope 路由器监控")
    }

    private func endActivity() {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    /// 睡眠期间 Task.sleep 停摆；唤醒后立即换一轮新的轮询任务（重置退避、立刻连接）。
    private func observeWakeIfNeeded() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                NSLog("AirScope: system wake → restart poll loop")
                self?.restart()
            }
        }
    }

    /// 延迟探测只在诊断页可见时运行，离开即停。
    private func updateLatencyProbe() {
        if page == .diagnostics {
            latency.start(getHost: { [weak self] in self?.currentHost ?? "192.168.1.1" },
                          useMock: useMock)
        } else {
            latency.stop()
        }
    }

    private func rebuildAdapter() {
        if useMock {
            adapter = MockRouterAdapter()
        } else {
            let host = UserDefaults.standard.string(forKey: "routerHost") ?? "192.168.1.1"
            do {
                adapter = try TPLinkAdapter(host: host, passwordProvider: {
                    KeychainStore.load() ?? ""
                })
            } catch {
                // 配置错误（主机名非法）在这里显性化；pollLoop 因 adapter 为空而停，
                // 连接卡片会显示失败原因。
                adapter = nil
                connectionState = .failed(error.localizedDescription)
                NSLog("AirScope: adapter build FAILED: \(error)")
            }
        }
    }

    var currentHost: String {
        if useMock { return "mock.local" }
        return UserDefaults.standard.string(forKey: "routerHost") ?? "192.168.1.1"
    }

    // MARK: 轮询

    private func pollLoop(epoch: Int) async {
        var attempt = 0
        while !Task.isCancelled, epoch == pollEpoch {
            guard let adapter else { break }
            do {
                if connectionState != .connected {
                    connectionState = attempt == 0 ? .connecting : .reconnecting(attempt: attempt)
                }
                NSLog("AirScope: poll round attempt=\(attempt)")
                let info = try await adapter.connect()
                // 已被新一轮 restart() 作废的循环：丢弃在途结果，不再写状态
                guard !Task.isCancelled, epoch == pollEpoch else { return }
                if routerInfo != info {
                    routerInfo = info
                }
                connectionState = .connected
                attempt = 0
                if lastPollError != nil { lastPollError = nil }

                // 合并快照：设备 + 状态一次请求
                if let tp = adapter as? TPLinkAdapter {
                    let (online, st) = try await tp.fetchSnapshot()
                    await apply(online: online, status: st)
                } else {
                    let online = try await adapter.fetchOnlineDevices()
                    let st = try await adapter.fetchRouterStatus()
                    await apply(online: online, status: st)
                }
                lastSync = Date()
                NSLog("AirScope: round ok, \(self.onlineCount) online")
            } catch {
                attempt += 1
                NSLog("AirScope: round FAILED (\(attempt)): \(error)")
                lastPollError = error.localizedDescription
                if connectionState == .connected || attempt == 1 {
                    await pushEvent(.routerError, name: error.localizedDescription)
                }
                connectionState = attempt >= 5
                    ? .failed("无法连接路由器（已重试 \(attempt) 次）")
                    : .reconnecting(attempt: attempt)
                // 指数退避：3s → 6 → 12 → 24 → 48（封顶 60）
                let backoff = min(60, pow(2, Double(attempt)) * 3)
                try? await Task.sleep(for: .seconds(backoff))
                continue
            }
            try? await Task.sleep(for: .seconds(pollInterval))
        }
        NSLog("AirScope: poll loop exited")
    }

    /// 应用一轮快照到登记中心与图表。
    private func apply(online: [NetworkDevice], status newStatus: RouterStatus) async {
        let now = Date()
        // 无变化不赋值：Observation 下每次赋值都触发全 UI 重渲染（轮询 3s 一轮）
        if status != newStatus { status = newStatus }

        // WAN 断连事件
        if lastWanUp != newStatus.wanConnected {
            await pushEvent(newStatus.wanConnected ? .wanUp : .wanDown, name: "WAN")
            lastWanUp = newStatus.wanConnected
        }

        // 历史 + 积分
        let down = Double(newStatus.wanDownloadBps ?? 0)
        let up = Double(newStatus.wanUploadBps ?? 0)
        wanHistory.append(.init(at: now, downBps: down, upBps: up))

        var totals = deviceTotals
        var accs = accumulators
        var seen = Set<String>()
        for d in online {
            seen.insert(d.mac.raw)
            var acc = accs[d.mac.raw] ?? TrafficAccumulator()
            acc.record(uploadBps: d.uploadSpeed ?? 0, downloadBps: d.downloadSpeed ?? 0, at: now)
            accs[d.mac.raw] = acc
            totals[d.mac.raw] = acc.total
            // 攒批落盘：满 30 条样本写一次（降低 IO 频率）
            sampleBatch.append((d.mac, now, Double(d.uploadSpeed ?? 0), Double(d.downloadSpeed ?? 0)))
        }
        if sampleBatch.count >= 30 {
            await store?.appendTrafficSamples(sampleBatch)
            sampleBatch.removeAll(keepingCapacity: true)
            // prune 是全索引范围 DELETE，节流到每小时一次
            if now.timeIntervalSince(lastPruneAt) >= 3600 {
                lastPruneAt = now
                await store?.prune()
            }
        }
        // 消失的设备结束积分段
        for mac in accs.keys where !seen.contains(mac) {
            accs[mac]?.markGap()
        }
        accumulators = accs
        if deviceTotals != totals { deviceTotals = totals }

        // 上下线事件（对比上一轮）
        for d in online where !lastOnlineMACs.contains(d.mac.raw) {
            let name = d.hostname?.nonEmpty ?? d.mac.display
            await pushEvent(.deviceOnline, name: name, mac: d.mac.raw)
        }
        for mac in lastOnlineMACs where !seen.contains(mac) {
            // 用登记中心里已知的名字，事件可读
            let name = devices.first { $0.device.mac.raw == mac }?.displayName ?? mac
            await pushEvent(.deviceOffline, name: name, mac: mac)
        }
        lastOnlineMACs = seen

        // 登记中心
        Task {
            let all = await registry.apply(onlineDevices: online, at: now)
            if devices != all { devices = all }
            applyAutoOpenIfNeeded()
        }
    }

    /// UI 验收钩子：首批在线设备就绪后模拟一次"点击设备行"（同一 openDevice 路径）。
    private func applyAutoOpenIfNeeded() {
        guard let n = autoOpenDeviceIndex else { return }
        let online = devices.filter { $0.device.isOnline }
        guard online.count >= min(n, online.count), !online.isEmpty else { return }
        autoOpenDeviceIndex = nil
        openDevice(online[n - 1].id)
    }

    private func pushEvent(_ kind: AppEvent.Kind, name: String, mac: String? = nil) async {
        let event = AppEvent(at: Date(), kind: kind, deviceName: name, deviceMAC: mac)
        events.insert(event, at: 0)
        if events.count > 100 { events.removeLast(events.count - 100) }
        // await 有序落库：串行队列上事件按发生顺序写入
        await store?.appendEvent(kind: kind.rawValue, payload: name, at: event.at)
    }

    // MARK: 派生数据

    var onlineCount: Int { devices.filter(\.device.isOnline).count }
    var offlineCount: Int { devices.count - onlineCount }
    var hasStore: Bool { store != nil }
    var totalDown: Int64 { status.wanDownloadBps ?? 0 }
    var totalUp: Int64 { status.wanUploadBps ?? 0 }

    var topTrafficDevices: [DeviceRegistry.Record] {
        devices
            .filter { $0.device.isOnline }
            .sorted { ($0.device.downloadSpeed ?? 0) > ($1.device.downloadSpeed ?? 0) }
            .prefix(6)
            .map { $0 }
    }

    // MARK: 设备操作

    func setAlias(_ name: String, for record: DeviceRegistry.Record) {
        Task {
            await registry.setAlias(name.isEmpty ? nil : name, for: record.device.mac)
            devices = await registry.all()
        }
    }

    func setKind(_ kind: DeviceKind?, for record: DeviceRegistry.Record) {
        Task {
            await registry.setKind(kind, for: record.device.mac)
            devices = await registry.all()
        }
    }

    // MARK: 历史采样（设备详情下钻）

    struct SamplePoint: Identifiable, Equatable {
        let id: Date
        let at: Date
        let upBps: Double
        let downBps: Double
    }

    /// 读取某设备自 from 起的速率采样；超过 240 点时按时间桶降采样到 ~120 点。
    func loadSamples(mac: MACAddress, from: Date) async -> [SamplePoint] {
        let raw = await store?.loadSamples(mac: mac, from: from) ?? []
        guard !raw.isEmpty else { return [] }
        guard raw.count > 240 else {
            return raw.map { SamplePoint(id: $0.at, at: $0.at, upBps: $0.upBps, downBps: $0.downBps) }
        }
        let bucketCount = 120
        let span = raw[raw.count - 1].at.timeIntervalSince(raw[0].at)
        guard span > 0 else { return [] }
        let bucketSize = span / Double(bucketCount)
        var buckets: [Int: (up: Double, down: Double, n: Int, at: Date)] = [:]
        for s in raw {
            let idx = min(bucketCount - 1, Int(s.at.timeIntervalSince(raw[0].at) / bucketSize))
            var b = buckets[idx] ?? (0, 0, 0, s.at)
            b.up += s.upBps; b.down += s.downBps; b.n += 1
            buckets[idx] = b
        }
        return buckets.keys.sorted().compactMap { idx in
            guard let b = buckets[idx], b.n > 0 else { return nil }
            let at = raw[0].at.addingTimeInterval(Double(idx) * bucketSize)
            return SamplePoint(id: at, at: at, upBps: b.up / Double(b.n), downBps: b.down / Double(b.n))
        }
    }

    // MARK: 诊断/分析（DiagnosticsView 用，全部来自本地 SQLite 与内存状态）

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

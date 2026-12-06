import Foundation
import AppKit
import SwiftUI
import Network
import AirScopeKit

/// 连接状态机（受管路由器模式使用）。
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
        // 消息本身是完整的短句（如「未设置路由器管理密码」），不再前缀"失败："
        case .failed(let m): m
        }
    }

    var isLive: Bool { self == .connected }
}

/// 监控模式偏好（Settings 配置项）。
enum MonitoringModePreference: String, CaseIterable, Identifiable {
    case auto
    case managed
    case localOnly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "自动识别（推荐）"
        case .managed: "仅受管路由器"
        case .localOnly: "仅本机观测"
        }
    }

    var caption: String {
        switch self {
        case .auto: "在家连接受管路由器；外出遇到酒店/公共 Wi-Fi 时自动切为本机观测"
        case .managed: "始终尝试连接上方配置的路由器管理地址"
        case .localOnly: "不请求路由器管理口，仅监控本机网卡速率、Wi-Fi 信号与外网状态"
        }
    }
}

/// 菜单栏图标旁的流量显示内容（设置页可选）。
enum MenuBarTrafficStyle: String, CaseIterable, Identifiable {
    case devices
    case speed
    case sessionTotal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .devices: "在线设备数"
        case .speed: "实时速率"
        case .sessionTotal: "会话累计"
        }
    }

    var caption: String {
        switch self {
        case .devices:
            "图标旁显示当前在线设备数（默认）"
        case .speed:
            "图标旁实时显示 ↓下行 / ↑上行 速率"
        case .sessionTotal:
            "图标旁显示本次运行累计的 ↓↑流量：受管模式为 WAN 速率观测积分，本机观测模式为本机网卡会话计数。此路由器固件不提供全天累计计数器"
        }
    }
}

/// 切入非受管（本机观测）模式的原因。
enum UnmanagedReason: Equatable {
    case userSelected
    case captivePortalDetected
    case differentNetwork(gateway: String, configuredHost: String)
    /// 受管路由器连不上或配置有误。带着归因：降级只是"先看本机"，后台仍按退避节奏探测，
    /// 恢复后自动切回——文案必须说清真实原因（密码没设置 ≠ 路由器不可达）。
    case routerUnavailable(ConnectionIssue)

    var title: String {
        switch self {
        case .userSelected: "本机观测模式"
        case .captivePortalDetected: "公共 / 认证 Wi-Fi（非受管）"
        case .differentNetwork: "非家庭网络（本机观测）"
        case .routerUnavailable: "路由器未连接（本机观测中）"
        }
    }

    var explanation: String {
        switch self {
        case .userSelected:
            "已在设置中设为仅观测本机网络，未向路由器后台发起请求。"
        case .captivePortalDetected:
            "检测到网页认证门户（常见于酒店、机场、咖啡馆），当前网络无法管理路由器后台，已自动切换为本机观测。"
        case .differentNetwork(let gw, let host):
            "当前网关为 \(gw)，与已配置的受管路由器（\(host)）不在同一网段，已自动切换为本机观测。"
        case .routerUnavailable(let issue):
            "\(issue.explanation)\(issue.fallbackNote)"
        }
    }
}

/// 当前实际运行模式。
enum MonitoringMode: Equatable {
    case managed
    case unmanaged(UnmanagedReason)

    var isUnmanaged: Bool {
        if case .unmanaged = self { return true }
        return false
    }

    var unmanagedReason: UnmanagedReason? {
        if case .unmanaged(let r) = self { return r }
        return nil
    }
}

/// 应用事件（新设备/离线/WAN 变化/公共网络与认证状态变化）。deviceMAC 用于点击跳转到设备详情。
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
        case captiveRequired
        case internetUp
        case internetDown
        case networkChanged

        /// 中文显示名。rawValue 是稳定存储键（SQLite/历史数据），改名或本地化都会损坏历史。
        var label: String {
            switch self {
            case .deviceOnline: "上线"
            case .deviceOffline: "离线"
            case .wanDown: "WAN 断开"
            case .wanUp: "WAN 恢复"
            case .routerError: "连接异常"
            case .captiveRequired: "需网页认证"
            case .internetUp: "外网恢复"
            case .internetDown: "外网断开"
            case .networkChanged: "网络切换"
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
        case .captiveRequired: "lock.open.trianglebadge.exclamationmark"
        case .internetUp: "globe"
        case .internetDown: "wifi.exclamationmark"
        case .networkChanged: "arrow.triangle.2.circlepath"
        }
    }

    /// 是否可以点击跳转到某台设备。
    var isDeviceEvent: Bool { deviceMAC != nil }
}

/// 主状态模型：受管路由器轮询 + 非受管/酒店 Wi-Fi 本机观测 + 登记中心 + 图表历史。
@MainActor
@Observable
final class AppModel {

    // MARK: 对 UI 发布的状态（受管模式）

    private(set) var devices: [DeviceRegistry.Record] = []
    private(set) var routerInfo: RouterInfo?
    private(set) var status = RouterStatus()
    private(set) var connectionState: ConnectionState = .disconnected
    private(set) var events: [AppEvent] = []
    private(set) var wanHistory = SpeedHistory()
    /// 最近一轮同步时间（受管轮询与本机观测轮询都会写）。
    internal(set) var lastSync: Date?
    /// 最近一轮**受管路由器**轮询成功的时间。与 lastSync 分开：降级期间本机观测也会刷新
    /// lastSync，受管数据（设备/速率）是否过期只能以这个为准。
    private(set) var lastRouterSync: Date?
    /// 路由器连接的失败归因与重试调度：连续失败次数、起点、下一次尝试时刻。
    /// UI 只读它来决定显示什么——不再把"已重试 N 次"这种内部计数摆给用户。
    private(set) var routerRetry = RetryTracker()
    /// 是否有受管连接请求在途（"立即重试"按钮据此禁用并给出反馈）。
    var isConnectingToRouter: Bool { inFlightRouterRequests > 0 }
    /// 每台设备会话内累计流量（display 用）。
    private(set) var deviceTotals: [String: TrafficAccumulator.Total] = [:]
    /// 受管 WAN 会话累计（App 启动以来的速率积分，字节）。路由器固件无累计计数器，
    /// 由每轮 WAN 速率 × 间隔积分；睡眠/断连造成的缺口不补（TrafficMath.stepBytes）。
    private(set) var sessionWanDownBytes: Int64 = 0
    private(set) var sessionWanUpBytes: Int64 = 0
    private var lastWanSampleAt: Date?

    // MARK: 对 UI 发布的状态（非受管 / 公共 Wi-Fi 本机观测）

    var monitoringMode: MonitoringMode = .managed
    var localNetwork: LocalNetworkSnapshot?
    var internetProbe = InternetProbeResult()
    var isProbingInternet = false
    var localTraffic: LocalTrafficSample?
    var localHistory = SpeedHistory()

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
    var modePreference: MonitoringModePreference = {
        let raw = UserDefaults.standard.string(forKey: "monitoringMode") ?? ""
        return MonitoringModePreference(rawValue: raw) ?? .auto
    }()
    var enableCaptiveProbe: Bool = {
        if UserDefaults.standard.object(forKey: "enableCaptiveProbe") == nil { return true }
        return UserDefaults.standard.bool(forKey: "enableCaptiveProbe")
    }()
    /// 菜单栏图标旁显示什么（设备数 / 实时速率 / 会话累计）。
    var menuBarTrafficStyle: MenuBarTrafficStyle = {
        let raw = UserDefaults.standard.string(forKey: "menuBarTrafficStyle") ?? ""
        return MenuBarTrafficStyle(rawValue: raw) ?? .devices
    }()

    /// 开发验收钩子：`-simulateHotel 1` 模拟未认证酒店 Wi-Fi；`-simulateHotelOnline 1` 模拟已认证酒店 Wi-Fi。
    let simulateHotelMode: SimulatedHotelMode?

    enum SimulatedHotelMode {
        case captiveRequired
        case online
    }

    // MARK: 内部

    private var adapter: (any RouterAdapter)?
    private var pollTask: Task<Void, Never>?
    /// 降级期间的路由器后台探测任务（与轮询循环并行，不阻塞本机观测节拍）。
    private var routerProbeTask: Task<Void, Never>?
    /// 在途的受管连接请求数。轮询循环与后台探测在切回受管模式的前后可能短暂重叠，
    /// 所以用计数而不是布尔——否则先结束的一方会把"连接中"清掉。
    private var inFlightRouterRequests = 0
    /// 轮询代际：restart() 换代后，旧循环里已在途的一轮结果直接作废，
    /// 不再写状态/推事件（避免与新循环交错产生重复事件）。
    private var pollEpoch = 0
    /// App Nap 防护令牌（beginActivity 返回值）。
    private var activityToken: NSObjectProtocol?
    private var wakeObserver: (any NSObjectProtocol)?
    private var pathMonitor: NWPathMonitor?
    private var lastObservedGatewaySignature: String?
    /// 一次性强制尝试受管路由器（用户点"尝试连回路由器"时置 true）。
    private var forceManagedOnce = false
    /// 本机网卡 64 位计数器差分状态机。
    internal var localTrafficCalc = InterfaceTrafficCalculator()
    internal var lastInternetProbeAt: Date = .distantPast
    internal var lastEffectiveCaptiveState: CaptivePortalState?
    internal var lastLoggedUnmanagedReason: UnmanagedReason?

    /// internal：诊断数据装配在 AppModel+Diagnostics.swift 扩展里需要访问。
    let store: SQLiteStore?
    private let registry: DeviceRegistry
    private var accumulators: [String: TrafficAccumulator] = [:]
    private var lastOnlineMACs: Set<String> = []
    private var lastWanUp = true
    private var sampleBatch: [(mac: MACAddress, at: Date, upBps: Double, downBps: Double)] = []
    /// 上次 prune 时间（节流：每小时最多一次）。
    private var lastPruneAt: Date = .distantPast
    /// UI 验收钩子：>0 时在首批设备出现后自动 openDevice 第 n 台在线设备。
    private var autoOpenDeviceIndex: Int?

    /// 网关/管理口延迟探测（诊断页用）。
    let latency = LatencyProbe()

    init() {
        let args = CommandLine.arguments
        // 开发便利（UI 验收）：-storePath <path> 把数据库指到别处（如临时文件），
        // 截图/模拟运行就不会往真实事件库里写测试事件。
        var storePath = SQLiteStore.defaultURL().path
        if let i = args.firstIndex(of: "-storePath"), i + 1 < args.count {
            storePath = args[i + 1]
        }
        let s = try? SQLiteStore(path: storePath)
        store = s
        registry = DeviceRegistry(offlineGrace: 90, store: s)
        // 开发便利（UI 验收）：-page <name> 启动直达某页；
        // -openDevice <n> 在首批设备出现后自动下钻第 n 台在线设备（与点击同一代码路径）；
        // -simulateHotel 1 / -simulateHotelOnline 1 模拟酒店网页认证 Wi-Fi。
        if let i = args.firstIndex(of: "-page"), i + 1 < args.count,
           let p = AppPage(rawValue: args[i + 1]) {
            page = p
        }
        if let i = args.firstIndex(of: "-openDevice"), i + 1 < args.count,
           let n = Int(args[i + 1]) {
            autoOpenDeviceIndex = n
        }
        if let i = args.firstIndex(of: "-simulateHotel"), i + 1 < args.count, args[i + 1] == "1" {
            simulateHotelMode = .captiveRequired
        } else if let i = args.firstIndex(of: "-simulateHotelOnline"), i + 1 < args.count, args[i + 1] == "1" {
            simulateHotelMode = .online
        } else {
            simulateHotelMode = nil
        }
    }

    // MARK: 单例（App/菜单栏/设置共享同一轮询）

    static let shared = AppModel()

    // MARK: 生命周期

    func start() {
        guard pollTask == nil else { return }
        beginActivity()
        observeWakeIfNeeded()
        observeNetworkPathIfNeeded()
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
        routerProbeTask?.cancel()
        routerProbeTask = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        latency.stop()
        endActivity()
    }

    /// Settings 变更或手动重连后重建适配器并立即重连。
    /// 失败调度一并清零：重启就是"重新评估"——改了密码/地址、唤醒、网络变化之后都应立刻再连一次，
    /// 而不是被上一次的退避或降级状态粘住。
    func restart() {
        pollTask?.cancel()
        routerProbeTask?.cancel()
        routerProbeTask = nil
        connectionState = .disconnected
        routerRetry = RetryTracker()
        adapter = nil
        rebuildAdapter()
        pollTask = newPollTask()
        updateLatencyProbe()
    }

    /// 用户手动尝试切回受管路由器（例如刚回到家，不想等自动切换）。
    func tryReconnectManagedRouter() {
        forceManagedOnce = true
        lastLoggedUnmanagedReason = nil
        if modePreference == .localOnly {
            modePreference = .auto
            UserDefaults.standard.set(MonitoringModePreference.auto.rawValue, forKey: "monitoringMode")
        }
        restart()
    }

    /// "立即重试"：受管模式下跳过当前退避等待；本机观测期间等同于"尝试连回路由器"。
    func retryRouterNow() {
        if isUnmanagedMode {
            tryReconnectManagedRouter()
        } else {
            routerRetry.skipWait()
        }
    }

    /// 切换监控模式偏好并立即生效。
    func setModePreference(_ pref: MonitoringModePreference) {
        modePreference = pref
        UserDefaults.standard.set(pref.rawValue, forKey: "monitoringMode")
        lastLoggedUnmanagedReason = nil
        restart()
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
            options: .userInitiated, reason: "AirScope 网络监控")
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
                self?.lastInternetProbeAt = .distantPast
                self?.restart()
            }
        }
    }

    /// 监听系统网络路径变化（离开酒店回到家 / 切换 Wi-Fi 时自动重新评估模式）。
    private func observeNetworkPathIfNeeded() {
        guard pathMonitor == nil, simulateHotelMode == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.handleSystemNetworkChange()
            }
        }
        monitor.start(queue: DispatchQueue(label: "AirScope.PathMonitor"))
        pathMonitor = monitor
    }

    private func handleSystemNetworkChange() async {
        guard !useMock, simulateHotelMode == nil else { return }
        let snap = HostEnvironment.capture()
        let sig = "\(snap.primaryInterface ?? "-")|\(snap.gatewayIP ?? "-")|\(snap.localIPv4 ?? "-")"
        if let prev = lastObservedGatewaySignature, prev != sig {
            NSLog("AirScope: network path changed (%@ → %@)", prev, sig)
            lastObservedGatewaySignature = sig
            localNetwork = snap
            localTrafficCalc.reset()
            lastInternetProbeAt = .distantPast
            lastLoggedUnmanagedReason = nil
            await pushEvent(.networkChanged,
                            name: snap.gatewayIP.map { "网关 \($0)" } ?? (snap.primaryInterface ?? "网络已变更"))
            restart()
        } else if lastObservedGatewaySignature == nil {
            lastObservedGatewaySignature = sig
        }
    }

    /// 延迟探测只在诊断页可见时运行，离开即停。
    /// 受管模式探测已配置路由器；非受管模式探测当前默认网关。
    /// AppModel 扩展（本机观测轮询）切模式时也会调用。
    func updateLatencyProbe() {
        if page == .diagnostics {
            latency.start(
                getHost: { [weak self] in self?.latencyTargetHost },
                useMock: useMock || simulateHotelMode != nil
            )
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
                    // 区分「没存过」与「存了但读不出来」：两者都不会自愈，但修复动作不同，
                    // 都不能再被笼统成空密码去盲目重试。
                    switch KeychainStore.read() {
                    case .password(let password): return password
                    case .notFound: throw TPError.passwordMissing
                    case .accessDenied(let status), .failed(let status):
                        throw KeychainStore.KeychainError.unhandled(status)
                    }
                })
            } catch {
                // 配置错误（主机名非法）在这里显性化：没有可重试的对象，带着归因进入失败态，
                // 连接横幅说明原因；自动模式下会据此降级为本机观测。
                adapter = nil
                routerRetry = RetryTracker()
                routerRetry.recordFailure(ConnectionIssue.classify(error, host: host))
                // 没有轮询循环在跑：不要在界面上倒计时一个不会发生的"自动重试"
                routerRetry.skipWait()
                connectionState = .failed(routerRetry.issue?.title ?? "路由器配置有误")
                NSLog("AirScope: adapter build FAILED: \(error)")
            }
        }
    }

    var currentHost: String {
        if useMock { return "mock.local" }
        return UserDefaults.standard.string(forKey: "routerHost") ?? "192.168.1.1"
    }

    /// 诊断页延迟探测目标：受管模式=路由器管理地址，非受管模式=当前默认网关。
    var latencyTargetHost: String? {
        if useMock { return "mock.local" }
        if isUnmanagedMode { return localNetwork?.gatewayIP }
        return currentHost
    }

    // MARK: 轮询

    private func pollLoop(epoch: Int) async {
        // 开发验收模式：模拟酒店网页认证 Wi-Fi
        if let sim = simulateHotelMode {
            await runSimulatedHotelLoop(mode: sim, epoch: epoch)
            return
        }

        while !Task.isCancelled, epoch == pollEpoch {
            // 1. 先检查是否应该进入本机观测（非受管）模式（零外发请求，毫秒级判定）
            if !useMock {
                let snap = HostEnvironment.capture()
                if localNetwork != snap { localNetwork = snap }
                let sig = "\(snap.primaryInterface ?? "-")|\(snap.gatewayIP ?? "-")|\(snap.localIPv4 ?? "-")"
                if lastObservedGatewaySignature == nil { lastObservedGatewaySignature = sig }

                if !forceManagedOnce, let reason = shouldUseUnmanagedMode(snapshot: snap) {
                    await enterAndTickUnmanaged(reason: reason, snapshot: snap, epoch: epoch)
                    // 因路由器降级时：到点发起一次后台探测（不阻塞本机观测节拍），成功即切回受管模式
                    if case .routerUnavailable = reason {
                        startRouterRecoveryProbeIfNeeded(epoch: epoch)
                    }
                    try? await Task.sleep(for: .seconds(pollInterval))
                    continue
                }
            }

            // 2. 受管路由器模式
            if monitoringMode != .managed {
                monitoringMode = .managed
                updateLatencyProbe()
            }
            forceManagedOnce = false

            // 管理地址非法：没有可重试的对象，保持失败态等用户改设置（restart 会重建）
            guard let adapter else { break }
            // 上一次失败后的退避等待（"立即重试"可打断）
            guard await waitForRouterAttempt(epoch: epoch) else { return }

            do {
                if connectionState != .connected {
                    connectionState = routerRetry.failures == 0
                        ? .connecting
                        : .reconnecting(attempt: routerRetry.failures)
                }
                let round = try await fetchManagedRound(adapter, epoch: epoch)
                // 已被新一轮 restart() 作废的循环：丢弃在途结果，不再写状态
                guard !Task.isCancelled, epoch == pollEpoch else { return }
                await apply(online: round.online, status: round.status)
                guard !Task.isCancelled, epoch == pollEpoch else { return }
                applyManagedSuccess(round.info)
                NSLog("AirScope: round ok, \(self.onlineCount) online")
            } catch {
                guard !Task.isCancelled, epoch == pollEpoch else { return }
                await handleRouterFailure(error)

                // 自动模式：路由器连不上（或配置有误）达到降级条件 → 回到循环顶部切入本机观测。
                // 降级后后台仍按退避节奏探测，恢复即自动切回，不需要用户盯着。
                if !useMock && modePreference == .auto && routerRetry.shouldFallBack {
                    continue
                }
                try? await Task.sleep(for: .seconds(pollInterval))
            }
        }
        NSLog("AirScope: poll loop exited")
    }

    /// 一轮完整的受管读取：登录 + 设备/状态快照。
    /// 结果先返回、由调用方确认轮询代际后再落状态（作废的循环不能写状态）。
    private func fetchManagedRound(_ adapter: any RouterAdapter, epoch: Int)
        async throws -> (info: RouterInfo, online: [NetworkDevice], status: RouterStatus) {
        inFlightRouterRequests += 1
        defer { inFlightRouterRequests -= 1 }
        let info = try await adapter.connect()
        guard !Task.isCancelled, epoch == pollEpoch else { throw CancellationError() }
        // 合并快照：设备 + 状态一次请求
        if let tp = adapter as? TPLinkAdapter {
            let (online, st) = try await tp.fetchSnapshot()
            return (info, online, st)
        }
        let online = try await adapter.fetchOnlineDevices()
        let st = try await adapter.fetchRouterStatus()
        return (info, online, st)
    }

    /// 一轮成功结果的收尾（设备快照已由 apply 落好）：同步时间必须在 apply 之后写，
    /// 否则界面会拿着"刚同步"的时间戳展示还没落地的数据。
    /// 全程无挂起：与"是否降级"的判定之间不能插入别的轮次。
    private func applyManagedSuccess(_ info: RouterInfo) {
        if routerInfo != info {
            routerInfo = info
        }
        connectionState = .connected
        routerRetry.recordSuccess()
        lastLoggedUnmanagedReason = nil
        lastRouterSync = Date()
        lastSync = lastRouterSync
    }

    /// 记录一次受管连接失败：归因 → 推进退避 → 连接状态 → 事件。
    /// 受管循环与降级期间的后台探测共用；后者不改 connectionState（本机观测期间它不参与展示）。
    private func handleRouterFailure(_ error: Error, updatingState: Bool = true) async {
        let previousKind = routerRetry.issue?.kind
        let issue = ConnectionIssue.classify(error, host: currentHost)
        let startsStreak = routerRetry.failures == 0
        routerRetry.recordFailure(issue)
        NSLog("AirScope: round FAILED (\(routerRetry.failures)): \(error) → \(issue.title)")
        // 事件只在一轮连续失败的起点、或原因变了时记一条（后台低速探测失败不刷屏）
        if startsStreak || previousKind != issue.kind {
            await pushEvent(.routerError, name: issue.title)
        }
        if updatingState {
            connectionState = routerRetry.showsAsFailed
                ? .failed(issue.title)
                : .reconnecting(attempt: routerRetry.failures)
        }
    }

    /// 退避等待：睡到下一次允许尝试的时刻；"立即重试"清空该时刻即可打断（0.5s 粒度）。
    /// 返回 false = 循环已被取消或作废。
    private func waitForRouterAttempt(epoch: Int) async -> Bool {
        while !Task.isCancelled, epoch == pollEpoch {
            // 到点（剩余 0）或没有排期（nil）都算可以尝试——不能只判 nil，否则到点后空转
            guard let remaining = routerRetry.timeUntilAttempt(), remaining > 0 else { return true }
            try? await Task.sleep(for: .seconds(min(remaining, 0.5)))
        }
        return false
    }

    /// 降级期间的路由器后台探测：到点且没有在途探测时发起。
    private func startRouterRecoveryProbeIfNeeded(epoch: Int) {
        guard routerProbeTask == nil, routerRetry.isDue(), let adapter else { return }
        routerProbeTask = Task {
            // 换代后由 restart() 负责清理：旧探测不得误清新探测的句柄
            defer { if epoch == pollEpoch { routerProbeTask = nil } }
            await probeRouterRecovery(adapter, epoch: epoch)
        }
    }

    private func probeRouterRecovery(_ adapter: any RouterAdapter, epoch: Int) async {
        do {
            let round = try await fetchManagedRound(adapter, epoch: epoch)
            guard !Task.isCancelled, epoch == pollEpoch else { return }
            guard case .unmanaged(.routerUnavailable) = monitoringMode else { return }
            // 先把这一轮数据落完，最后再切回受管模式（切换之后不再有挂起）：
            // 否则轮询循环可能在数据落一半时就并行开新一轮，产生重复事件
            await apply(online: round.online, status: round.status)
            guard !Task.isCancelled, epoch == pollEpoch else { return }
            NSLog("AirScope: router recovered → back to managed mode")
            applyManagedSuccess(round.info)
            monitoringMode = .managed
            updateLatencyProbe()
        } catch {
            guard !Task.isCancelled, epoch == pollEpoch else { return }
            NSLog("AirScope: background probe FAILED: \(error)")
            await handleRouterFailure(error, updatingState: false)
        }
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
        // 受管 WAN 会话累计：速率 × 轮询间隔；缺口（睡眠/断连）不计入，起点照常推进
        sessionWanDownBytes += TrafficMath.stepBytes(from: lastWanSampleAt, to: now, rateBps: down) ?? 0
        sessionWanUpBytes += TrafficMath.stepBytes(from: lastWanSampleAt, to: now, rateBps: up) ?? 0
        lastWanSampleAt = now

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

    internal func pushEvent(_ kind: AppEvent.Kind, name: String, mac: String? = nil) async {
        let event = AppEvent(at: Date(), kind: kind, deviceName: name, deviceMAC: mac)
        events.insert(event, at: 0)
        if events.count > 100 { events.removeLast(events.count - 100) }
        // await 有序落库：串行队列上事件按发生顺序写入
        await store?.appendEvent(kind: kind.rawValue, payload: name, at: event.at)
    }

    // MARK: 派生数据

    var isUnmanagedMode: Bool { monitoringMode.isUnmanaged }
    var onlineCount: Int { devices.filter(\.device.isOnline).count }
    var offlineCount: Int { devices.count - onlineCount }
    var hasStore: Bool { store != nil }
    var totalDown: Int64 { status.wanDownloadBps ?? 0 }
    var totalUp: Int64 { status.wanUploadBps ?? 0 }

    /// 当前连续失败的归因（受管循环与降级后的后台探测共用）。
    var connectionIssue: ConnectionIssue? { routerRetry.issue }

    /// 受管数据是否已过期：断连超过宽限期（或从未同步）后，设备数/速率都停在旧快照，
    /// 不能再当实时值展示——菜单栏去掉设备数、速率显示为「—」并标出数据停留的时刻。
    var isManagedDataStale: Bool {
        if connectionState.isLive { return false }
        guard let lastRouterSync else { return true }
        return Date().timeIntervalSince(lastRouterSync) > 60
    }

    /// 受管实时速率：数据过期时为 nil（界面显示「—」而不是断连前的旧值）。
    var liveDownBps: Int64? { isManagedDataStale ? nil : totalDown }
    var liveUpBps: Int64? { isManagedDataStale ? nil : totalUp }

    /// 当前模式下的有效上下行速率（受管=全网 WAN，非受管=本机网卡）。
    var activeDownBps: Int64 {
        isUnmanagedMode ? (localTraffic?.downBps ?? 0) : totalDown
    }

    var activeUpBps: Int64 {
        isUnmanagedMode ? (localTraffic?.upBps ?? 0) : totalUp
    }

    var activeHistoryPoints: [SpeedHistory.Point] {
        isUnmanagedMode ? localHistory.all : wanHistory.all
    }

    /// 菜单栏实时速率数据源：受管= WAN（数据过期为 nil），本机观测= 网卡。
    var menuBarLiveTraffic: (down: Int64, up: Int64)? {
        if isUnmanagedMode {
            guard let t = localTraffic else { return nil }
            return (t.downBps, t.upBps)
        }
        guard connectionState.isLive, !isManagedDataStale else { return nil }
        return (totalDown, totalUp)
    }

    /// 菜单栏会话累计数据源：受管= WAN 积分（断连期间冻结但如实显示），本机观测= 网卡会话计数。
    var menuBarSessionTotals: (down: Int64, up: Int64)? {
        if isUnmanagedMode {
            guard let t = localTraffic else { return nil }
            return (t.sessionDownBytes, t.sessionUpBytes)
        }
        return (sessionWanDownBytes, sessionWanUpBytes)
    }

    /// 菜单栏图标三态（兼容受管与非受管公共网络）。
    var menuBarSymbol: String {
        if isUnmanagedMode {
            guard localNetwork?.isConnectedToLAN == true else { return "wifi.slash" }
            if effectiveCaptiveState.needsLogin { return "wifi.exclamationmark" }
            if case .offline = effectiveCaptiveState { return "wifi.exclamationmark" }
            return localNetwork?.isWiFi == true ? "wifi" : "network"
        }
        if connectionState.isLive {
            return status.wanConnected ? "wifi" : "wifi.exclamationmark"
        }
        return "wifi.slash"
    }

    /// 菜单栏图标右侧紧凑文案。设备数 / 实时速率 / 会话累计由设置（menuBarTrafficStyle）决定；
    /// 断连与数据过期时一律不显示数值，只留断连图标。
    var menuBarLabel: String {
        if isUnmanagedMode {
            guard localNetwork?.isConnectedToLAN == true else { return "" }
            if effectiveCaptiveState.needsLogin { return "认证" }
            switch menuBarTrafficStyle {
            case .devices:
                // 原行为：有可观下行时显示下行速率，否则显示"本机"
                let down = localTraffic?.downBps ?? 0
                return down >= 10_000 ? Fmt.compactBps(down) : "本机"
            case .speed:
                return menuBarLiveTraffic.map { "↓\(Fmt.compactBps($0.down)) ↑\(Fmt.compactBps($0.up))" } ?? ""
            case .sessionTotal:
                return menuBarSessionTotals.map { "↓\(Fmt.compactBytes($0.down)) ↑\(Fmt.compactBytes($0.up))" } ?? ""
            }
        }
        guard connectionState.isLive, !isManagedDataStale else { return "" }
        switch menuBarTrafficStyle {
        case .devices: return "\(onlineCount)"
        case .speed:
            return menuBarLiveTraffic.map { "↓\(Fmt.compactBps($0.down)) ↑\(Fmt.compactBps($0.up))" } ?? ""
        case .sessionTotal:
            return menuBarSessionTotals.map { "↓\(Fmt.compactBytes($0.down)) ↑\(Fmt.compactBytes($0.up))" } ?? ""
        }
    }

    /// 是否在菜单栏显示 wifi 状态符号。选中速率/会话累计且数据正常时，上下行箭头
    /// 本身就是"在线且在动"的指示，不再重复放 wifi 图标；异常态（断连/待认证/过期）必须显示。
    var showsMenuBarStatusSymbol: Bool {
        if isUnmanagedMode {
            guard localNetwork?.isConnectedToLAN == true else { return true }
            if effectiveCaptiveState.needsLogin { return true }
            return menuBarTrafficStyle == .devices
        }
        guard connectionState.isLive, !isManagedDataStale else { return true }
        return menuBarTrafficStyle == .devices
    }

    /// 是否显示实时上下行指示箭头：有实时数据时显示；待网页认证时不显示（让位给认证状态）。
    var showsMenuBarTrafficArrows: Bool {
        guard menuBarLiveTraffic != nil else { return false }
        if isUnmanagedMode && effectiveCaptiveState.needsLogin { return false }
        return true
    }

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

    // MARK: 非受管/酒店网络观测 → 见 AppModel+LocalNetwork.swift
    // MARK: 诊断/分析 → 见 AppModel+Diagnostics.swift
}

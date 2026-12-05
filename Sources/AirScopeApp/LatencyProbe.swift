import Foundation
import Network

/// 网关/管理口延迟探测：仅向当前路由器或局域网网关发起只读探测（绕过本地代理，零外部请求），
/// 以「请求发出 → 收到响应/握手建立」耗时作为延迟。失败/超时如实记为 nil。
@MainActor
@Observable
final class LatencyProbe {

    struct Point: Identifiable, Equatable {
        let id = UUID()
        let at: Date
        /// nil = 本次探测失败（超时/无法解析/连接拒绝）
        let ms: Double?
    }

    private(set) var samples: [Point] = []
    private(set) var activeTarget: String?
    private var task: Task<Void, Never>?
    private let capacity = 120
    private let interval: TimeInterval = 5

    func start(getHost: @escaping () -> String?, useMock: Bool) {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let host = getHost()
                if host != self.activeTarget {
                    self.activeTarget = host
                    self.samples.removeAll()
                }
                if let host, !host.isEmpty {
                    let ms: Double?
                    if useMock {
                        // Mock / 演示模式：模拟局域网网关延迟
                        ms = Double.random(in: 1.5...4.5)
                    } else {
                        ms = await Self.probe(host: host)
                    }
                    self.samples.append(Point(at: Date(), ms: ms))
                    if self.samples.count > self.capacity {
                        self.samples.removeFirst(self.samples.count - self.capacity)
                    }
                }
                try? await Task.sleep(for: .seconds(self.interval))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// 最近样本窗口的 min/avg/max 与失败次数。
    func stats() -> (min: Double, avg: Double, max: Double, failures: Int)? {
        let values = samples.compactMap(\.ms)
        guard !values.isEmpty else { return nil }
        let min = values.min()!
        let max = values.max()!
        let avg = values.reduce(0, +) / Double(values.count)
        return (min, avg, max, samples.count - values.count)
    }

    /// 先尝试直连 HTTP 首页（绕过本地代理，任何 HTTP 响应均算链路可达）；
    /// 酒店/企业网关常关闭 80 端口，失败时自动回退到 TCP 53/443 握手测 RTT。
    nonisolated static func probe(host: String, timeout: TimeInterval = 2) async -> Double? {
        if let httpMs = await httpProbe(host: host, timeout: timeout) {
            return httpMs
        }
        if let dnsTCP = await tcpProbe(host: host, port: 53, timeout: min(timeout, 1.2)) {
            return dnsTCP
        }
        return await tcpProbe(host: host, port: 443, timeout: min(timeout, 1.2))
    }

    private nonisolated static func httpProbe(host: String, timeout: TimeInterval) async -> Double? {
        guard let url = URL(string: "http://\(host)/") else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // 直连局域网网关，避免本地系统代理（如 127.0.0.1）劫持或引入代理延迟
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let start = Date()
        do {
            _ = try await session.data(for: request)
            return Date().timeIntervalSince(start) * 1000
        } catch {
            return nil
        }
    }

    /// 轻量 TCP 握手耗时（毫秒），仅建立连接立即取消，不发送应用数据。
    private nonisolated static func tcpProbe(host: String, port: UInt16, timeout: TimeInterval) async -> Double? {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let start = Date()

        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "AirScope.LatencyProbe.tcp")
            final class Once: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                func claim() -> Bool {
                    lock.lock(); defer { lock.unlock() }
                    guard !done else { return false }
                    done = true
                    return true
                }
            }
            let once = Once()

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                if once.claim() {
                    connection.cancel()
                    continuation.resume(returning: nil)
                }
            }
            timer.resume()

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() {
                        let ms = Date().timeIntervalSince(start) * 1000
                        timer.cancel()
                        connection.cancel()
                        continuation.resume(returning: ms)
                    }
                case .failed, .cancelled:
                    if once.claim() {
                        timer.cancel()
                        connection.cancel()
                        continuation.resume(returning: nil)
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }
}

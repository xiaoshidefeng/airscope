import Foundation

/// 管理口延迟探测：对路由器管理地址发一次只读 GET（同协议约束：仅路由器、零外部请求），
/// 以「请求发出 → 收到响应」耗时作为延迟。失败/超时如实记为 nil。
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
    private var task: Task<Void, Never>?
    private let capacity = 120
    private let interval: TimeInterval = 5

    func start(getHost: @escaping () -> String, useMock: Bool) {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let host = getHost()
                let ms: Double?
                if useMock {
                    // Mock 数据源本就是假的：延迟也用模拟值，UI 全链路可验
                    ms = Double.random(in: 1.5...4)
                } else {
                    ms = await Self.probe(host: host)
                }
                self.samples.append(Point(at: Date(), ms: ms))
                if self.samples.count > self.capacity {
                    self.samples.removeFirst(self.samples.count - self.capacity)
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

    /// 只读 GET 首页的往返耗时（ms）；失败或超时返回 nil。
    nonisolated static func probe(host: String, timeout: TimeInterval = 2) async -> Double? {
        guard let url = URL(string: "http://\(host)/") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let start = Date()
        do {
            _ = try await URLSession.shared.data(for: request)
            return Date().timeIntervalSince(start) * 1000
        } catch {
            return nil
        }
    }
}

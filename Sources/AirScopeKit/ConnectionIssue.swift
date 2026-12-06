import Foundation

/// 一次受管路由器连接失败的归因。决定两件事：重试节奏（`RetrySchedule`）与给用户的说明/修复入口。
///
/// 关键区分是「重试能不能自愈」：超时、重启、会话过期属于瞬时故障，退避重试即可；
/// 密码没设置/不正确、管理地址不是路由器后台属于配置问题——再重试也不会成功，
/// 只低速探测等用户处理，并把真实原因和修复入口摆到界面上。
public struct ConnectionIssue: Equatable, Sendable {

    public enum Kind: Equatable, Sendable {
        /// 连不上 / 超时 / 会话过期：瞬时故障。
        case unreachable
        /// 钥匙串里没有路由器密码（从未保存或已被删除）。
        case passwordMissing
        /// 钥匙串里有条目，但当前签名的 App 不被信任（重新打包后常见）。
        case keychainDenied(OSStatus)
        /// 路由器拒绝了登录：密码不正确。
        case passwordRejected
        /// 地址可达，但响应不像受管路由器后台（跨主机跳转 / 拒绝只读请求 / 非 JSON）。
        case wrongTarget
        /// 管理地址本身非法，适配器无法构建。
        case invalidHost
        /// 未归类：按瞬时故障处理（宁可多试几次，也不能漏掉自愈）。
        case unknown
    }

    /// 用户该去哪儿修（决定界面上的主按钮）。
    public enum Fix: Equatable, Sendable {
        /// 去设置里填写/更新管理密码。
        case enterPassword
        /// 去设置里核对管理地址与网络。
        case checkSettings
    }

    public var kind: Kind
    /// 一句话原因（界面标题，如「未设置路由器管理密码」）。
    public var title: String
    /// 怎么回事 + 接下来会怎样。不含密码、stok 等敏感信息。
    public var explanation: String
    /// 原始技术细节（诊断排障用），已被 explanation 覆盖时界面不重复展示。
    public var technicalDetail: String?
    /// 重试能否自愈。false = 需要用户处理，重试只是低速兜底。
    public var isRetryable: Bool

    public init(kind: Kind, title: String, explanation: String,
                technicalDetail: String? = nil, isRetryable: Bool) {
        self.kind = kind
        self.title = title
        self.explanation = explanation
        self.technicalDetail = technicalDetail
        self.isRetryable = isRetryable
    }

    /// 修复入口：凭据问题去填密码，其余去核对地址/网络。
    public var fix: Fix {
        switch kind {
        case .passwordMissing, .keychainDenied, .passwordRejected: .enterPassword
        case .unreachable, .wrongTarget, .invalidHost, .unknown: .checkSettings
        }
    }

    /// 修复按钮文案（如「设置管理密码…」）。
    public var actionTitle: String {
        switch kind {
        case .passwordMissing: "设置管理密码…"
        case .keychainDenied: "重新保存密码…"
        case .passwordRejected: "更新管理密码…"
        case .unreachable, .wrongTarget, .invalidHost, .unknown: "检查设置…"
        }
    }

    /// 降级为本机观测时接在 explanation 后面的衔接句（说明当前在看什么、何时切回）。
    public var fallbackNote: String {
        isRetryable
            ? "期间先切换为本机观测。"
            : "修复之前，AirScope 先切换为本机观测。"
    }

    // MARK: - 归因

    /// 把任意错误归因。host 只用于拼「连接超时（192.168.1.1 没有响应）」这类带上下文的文案。
    public static func classify(_ error: Error, host: String) -> ConnectionIssue {
        switch error {
        case let tp as TPError:
            return classify(tp, host: host)
        case let keychain as KeychainStore.KeychainError:
            let status = if case .unhandled(let s) = keychain { s } else { errSecSuccess }
            return ConnectionIssue(kind: .keychainDenied(status),
                                   title: "钥匙串拒绝提供路由器密码",
                                   explanation: keychain.description,
                                   isRetryable: false)
        case let urlError as URLError:
            return unreachable(describe(urlError, host: host))
        default:
            return ConnectionIssue(kind: .unknown,
                                   title: "路由器连接出错",
                                   explanation: "遇到未预期的错误，AirScope 会继续自动重试。",
                                   technicalDetail: error.localizedDescription,
                                   isRetryable: true)
        }
    }

    private static func classify(_ error: TPError, host: String) -> ConnectionIssue {
        switch error {
        case .passwordMissing:
            return ConnectionIssue(kind: .passwordMissing,
                                   title: "未设置路由器管理密码",
                                   explanation: "钥匙串里没有保存路由器的管理密码，无法登录路由器后台。请到设置中填写。",
                                   isRetryable: false)
        case .authFailed(let detail):
            return ConnectionIssue(kind: .passwordRejected,
                                   title: "路由器管理密码不正确",
                                   explanation: "路由器拒绝了登录。请确认密码后在设置中更新；AirScope 已放慢自动重试，不会反复尝试登录。",
                                   technicalDetail: detail,
                                   isRetryable: false)
        case .unreachable(let message):
            if message.hasPrefix("无效主机名") {
                return ConnectionIssue(kind: .invalidHost,
                                       title: "管理地址无效",
                                       explanation: "「\(host)」不是合法的主机名或 IP 地址，无法发起连接。请在设置中更正管理地址。",
                                       technicalDetail: message,
                                       isRetryable: false)
            }
            return unreachable("路由器管理页返回异常（\(message)）")
        case .sessionExpired:
            return unreachable("路由器会话已失效", tail: "正在自动重新登录。")
        case .invalidRequest(let code):
            return wrongTarget(host, detail: "路由器拒绝数据请求（code \(code)）")
        case .invalidResponse(let message):
            return wrongTarget(host, detail: message)
        case .redirected:
            return wrongTarget(host, detail: "请求被重定向到了其他主机")
        }
    }

    /// 瞬时故障：detail 是具体现象（超时/被拒/HTTP 异常），后接「不用手动处理」的预期。
    private static func unreachable(_ detail: String,
                                    tail: String = "AirScope 会自动重试，恢复后无需手动处理。") -> ConnectionIssue {
        ConnectionIssue(kind: .unreachable,
                        title: "连不上路由器",
                        explanation: "\(detail)。\(tail)",
                        technicalDetail: detail,
                        isRetryable: true)
    }

    private static func wrongTarget(_ host: String, detail: String) -> ConnectionIssue {
        ConnectionIssue(kind: .wrongTarget,
                        title: "该地址不是路由器管理页",
                        explanation: "\(host) 的响应不像 TP-Link 路由器后台（\(detail)）。可能是网页认证门户、其他设备，或固件版本不受支持；请核对设置里的管理地址。",
                        technicalDetail: detail,
                        isRetryable: false)
    }

    /// URLError → 用户能看懂的现象描述（系统默认文案是英文且带内部术语）。
    private static func describe(_ error: URLError, host: String) -> String {
        switch error.code {
        case .timedOut: "连接超时（\(host) 没有响应）"
        case .cannotConnectToHost: "连接被 \(host) 拒绝"
        case .networkConnectionLost, .notConnectedToInternet, .dataNotAllowed:
            "本机当前没有可用的网络连接"
        case .cannotFindHost, .dnsLookupFailed: "找不到 \(host)（域名解析失败）"
        case .secureConnectionFailed: "与 \(host) 的安全连接失败"
        default: error.localizedDescription
        }
    }
}

// MARK: - 重试节奏

public enum RetrySchedule {

    /// 瞬时故障连续多少次后，界面从「正在重连」转为「失败」态（不再显示"第 N 次尝试"）。
    public static let failedAfterFailures = 5
    /// 自动模式下连续失败多少次后降级为本机观测（配置类问题第一次就降级）。
    public static let fallbackAfterFailures = 2

    /// 失败后的等待时长。
    /// - 瞬时故障：6s → 12 → 24 → 48 → 60（封顶）
    /// - 需要用户处理：60s → 120 → 240 → 480 → 600（封顶）。重试不可能成功，只为
    ///   「用户在 App 之外修好（如重新种入钥匙串）后能自动恢复」低速兜底，不高频空转。
    public static func backoff(failures: Int, isRetryable: Bool) -> TimeInterval {
        let n = max(1, failures)
        if isRetryable { return min(60, pow(2, Double(n)) * 3) }
        return min(600, 60 * pow(2, Double(min(n - 1, 4))))
    }
}

/// 连续失败的状态跟踪（受管轮询循环与降级期间的后台探测共用同一份）。
public struct RetryTracker: Equatable, Sendable {
    public init() {}

    /// 连续失败次数（成功一轮即清零）。
    public private(set) var failures = 0
    /// 本轮连续失败的起点（界面显示「已持续多久」，代替无意义的累计重试次数）。
    public private(set) var failingSince: Date?
    /// 最近一次失败的归因；成功后清空。
    public private(set) var issue: ConnectionIssue?
    /// 下一次允许尝试的时刻；nil = 可以立即尝试。
    public private(set) var nextAttemptAt: Date?

    public mutating func recordFailure(_ issue: ConnectionIssue, at now: Date = Date()) {
        if failures == 0 { failingSince = now }
        failures += 1
        self.issue = issue
        nextAttemptAt = now.addingTimeInterval(
            RetrySchedule.backoff(failures: failures, isRetryable: issue.isRetryable))
    }

    public mutating func recordSuccess() {
        self = RetryTracker()
    }

    /// 「立即重试」：清掉退避等待，下一轮立刻尝试。
    public mutating func skipWait() {
        nextAttemptAt = nil
    }

    /// 距下一次允许尝试还有多久；nil = 没有排期（可以立即尝试）。
    /// 注意到点后返回的是 0 而不是 nil——判断"现在能不能试"请用 `isDue`。
    public func timeUntilAttempt(at now: Date = Date()) -> TimeInterval? {
        guard let nextAttemptAt else { return nil }
        return max(0, nextAttemptAt.timeIntervalSince(now))
    }

    /// 现在是否允许发起下一次尝试（没有排期，或排期已到）。
    public func isDue(at now: Date = Date()) -> Bool {
        timeUntilAttempt(at: now).map { $0 <= 0 } ?? true
    }

    /// 界面该显示为「失败」还是「正在重连」：配置类问题第一次就失败，瞬时故障连续 5 次。
    public var showsAsFailed: Bool {
        guard let issue else { return false }
        return !issue.isRetryable || failures >= RetrySchedule.failedAfterFailures
    }

    /// 自动模式下是否该降级为本机观测：配置类问题立即降级，瞬时故障连续 2 次。
    public var shouldFallBack: Bool {
        guard let issue else { return false }
        return !issue.isRetryable || failures >= RetrySchedule.fallbackAfterFailures
    }
}

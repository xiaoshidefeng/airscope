import Foundation
import Testing
@testable import AirScopeKit

/// 连不上路由器时的归因与重试节奏：决定界面说什么、后台以什么频率再试。
@Suite("连接失败归因与重试节奏")
struct ConnectionIssueTests {

    private let host = "192.168.1.1"

    @Test("密码缺失 / 被拒 / 钥匙串拒访：重试不能自愈，修复入口是设置密码")
    func credentialIssuesNeedUserAction() {
        let missing = ConnectionIssue.classify(TPError.passwordMissing, host: host)
        #expect(missing.kind == .passwordMissing)
        #expect(missing.isRetryable == false)
        #expect(missing.fix == .enterPassword)
        #expect(missing.title == "未设置路由器管理密码")

        let rejected = ConnectionIssue.classify(TPError.authFailed(detail: "error_code=-40401"), host: host)
        #expect(rejected.kind == .passwordRejected)
        #expect(rejected.isRetryable == false)
        #expect(rejected.fix == .enterPassword)
        #expect(rejected.technicalDetail?.contains("-40401") == true)

        let denied = ConnectionIssue.classify(
            KeychainStore.KeychainError.unhandled(errSecInteractionNotAllowed), host: host)
        #expect(denied.kind == .keychainDenied(errSecInteractionNotAllowed))
        #expect(denied.isRetryable == false)
        #expect(denied.fix == .enterPassword)
        // 沿用 KeychainError 里已有的可操作指引
        #expect(denied.explanation.contains("删除旧条目"))
    }

    @Test("超时 / 断网 / HTTP 异常 / 会话过期：瞬时故障，重试可自愈")
    func transientIssuesRetry() {
        let timeout = ConnectionIssue.classify(URLError(.timedOut), host: host)
        #expect(timeout.kind == .unreachable)
        #expect(timeout.isRetryable)
        // 系统默认的英文 "The request timed out." 换成带上下文的中文现象
        #expect(timeout.explanation.contains("连接超时"))
        #expect(timeout.explanation.contains(host))

        let offline = ConnectionIssue.classify(URLError(.notConnectedToInternet), host: host)
        #expect(offline.kind == .unreachable)
        #expect(offline.explanation.contains("没有可用的网络连接"))

        let http = ConnectionIssue.classify(TPError.unreachable("HTTP 503 @ /"), host: host)
        #expect(http.kind == .unreachable)
        #expect(http.isRetryable)

        let expired = ConnectionIssue.classify(TPError.sessionExpired, host: host)
        #expect(expired.kind == .unreachable)
        #expect(expired.isRetryable)
    }

    @Test("重定向 / 请求被拒 / 响应异常：不是路由器后台，需核对管理地址")
    func wrongTargetNeedsSettings() {
        let redirected = ConnectionIssue.classify(TPError.redirected, host: host)
        #expect(redirected.kind == .wrongTarget)
        #expect(redirected.isRetryable == false)
        #expect(redirected.fix == .checkSettings)
        #expect(redirected.explanation.contains(host))

        let refused = ConnectionIssue.classify(TPError.invalidRequest(code: -40101), host: host)
        #expect(refused.kind == .wrongTarget)
        #expect(refused.technicalDetail?.contains("-40101") == true)

        let html = ConnectionIssue.classify(TPError.invalidResponse("登录响应非 JSON"), host: host)
        #expect(html.kind == .wrongTarget)
        #expect(html.fix == .checkSettings)
    }

    @Test("管理地址非法与未归类错误")
    func invalidHostAndUnknown() {
        let badHost = ConnectionIssue.classify(TPError.unreachable("无效主机名：bad host"), host: "bad host")
        #expect(badHost.kind == .invalidHost)
        #expect(badHost.isRetryable == false)
        #expect(badHost.explanation.contains("bad host"))

        let unknown = ConnectionIssue.classify(CancellationError(), host: host)
        #expect(unknown.kind == .unknown)
        // 未归类按瞬时故障处理：宁可多试，不能漏掉自愈
        #expect(unknown.isRetryable)
    }

    @Test("退避：瞬时 6s→60s 封顶；配置类 60s→600s 封顶")
    func backoffSchedule() {
        let transient = (1...7).map { RetrySchedule.backoff(failures: $0, isRetryable: true) }
        #expect(transient == [6, 12, 24, 48, 60, 60, 60])

        let needsUser = (1...7).map { RetrySchedule.backoff(failures: $0, isRetryable: false) }
        #expect(needsUser == [60, 120, 240, 480, 600, 600, 600])

        // 非法入参按第一次失败处理
        #expect(RetrySchedule.backoff(failures: 0, isRetryable: true) == 6)
    }

    @Test("重试跟踪：失败推进退避与起点，立即重试跳过等待，成功清零")
    func trackerLifecycle() {
        let missing = ConnectionIssue.classify(TPError.passwordMissing, host: host)
        var tracker = RetryTracker()
        #expect(tracker.timeUntilAttempt() == nil)
        #expect(tracker.showsAsFailed == false)
        #expect(tracker.shouldFallBack == false)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        tracker.recordFailure(missing, at: t0)
        #expect(tracker.failures == 1)
        #expect(tracker.failingSince == t0)
        #expect(tracker.issue == missing)
        #expect(tracker.nextAttemptAt == t0.addingTimeInterval(60))
        // 配置类问题：第一次失败就该进入失败态并降级，不再"重连中"
        #expect(tracker.showsAsFailed)
        #expect(tracker.shouldFallBack)
        #expect(tracker.timeUntilAttempt(at: t0.addingTimeInterval(30)) == 30)
        #expect(tracker.timeUntilAttempt(at: t0.addingTimeInterval(120)) == 0)
        // 到点：剩余时间是 0 而不是 nil——isDue 必须认 0，否则等待方到点后会一直空转
        #expect(tracker.isDue(at: t0.addingTimeInterval(60)))
        #expect(tracker.isDue(at: t0.addingTimeInterval(999)))
        #expect(tracker.isDue(at: t0.addingTimeInterval(59)) == false)
        #expect(RetryTracker().isDue(at: t0))

        tracker.skipWait()
        #expect(tracker.timeUntilAttempt(at: t0) == nil)
        #expect(tracker.isDue(at: t0))

        tracker.recordSuccess()
        #expect(tracker == RetryTracker())
    }

    @Test("重试跟踪：瞬时故障第 2 次降级、第 5 次进入失败态，起点不随失败刷新")
    func transientThresholds() {
        let timeout = ConnectionIssue.classify(URLError(.timedOut), host: host)
        var tracker = RetryTracker()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        tracker.recordFailure(timeout, at: t0)
        #expect(tracker.shouldFallBack == false)
        #expect(tracker.showsAsFailed == false)
        #expect(tracker.nextAttemptAt == t0.addingTimeInterval(6))

        tracker.recordFailure(timeout, at: t0.addingTimeInterval(7))
        #expect(tracker.shouldFallBack)
        #expect(tracker.showsAsFailed == false)
        #expect(tracker.failingSince == t0)
        #expect(tracker.nextAttemptAt == t0.addingTimeInterval(7 + 12))

        // 再失败 3 次（第 3/4/5 次）→ 进入失败态；起点仍是第一次失败的时刻
        for offset in 20...22 {
            tracker.recordFailure(timeout, at: t0.addingTimeInterval(Double(offset)))
        }
        #expect(tracker.failures == 5)
        #expect(tracker.showsAsFailed)
        #expect(tracker.failingSince == t0)
    }

    @Test("归因变化被保留：先断网后密码错，issue 跟着更新")
    func issueTracksLatestFailure() {
        var tracker = RetryTracker()
        tracker.recordFailure(ConnectionIssue.classify(URLError(.timedOut), host: host))
        tracker.recordFailure(ConnectionIssue.classify(TPError.passwordMissing, host: host))
        #expect(tracker.issue?.kind == .passwordMissing)
        #expect(tracker.failures == 2)
    }
}

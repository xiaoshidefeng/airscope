import Testing
import Foundation
@testable import AirScopeKit

/// RFC 8908 Captive Portal API JSON 解析。
@Suite("Captive Portal API 解析")
struct CaptiveAPIParsingTests {

    @Test("完整字段解析（user-portal-url / venue / 剩余时长与配额）")
    func fullParse() {
        let json = """
        {
          "captive": true,
          "user-portal-url": "https://portal.example.com/login",
          "venue-info-url": "https://portal.example.com/info",
          "seconds-remaining": 3600,
          "bytes-remaining": 1048576,
          "can-extend-session": true,
          "can-extend-session-duration": 7200
        }
        """
        let resp = InternetProbe.parseCaptiveAPI(data: Data(json.utf8))
        #expect(resp != nil)
        #expect(resp?.captive == true)
        #expect(resp?.userPortalURL?.host == "portal.example.com")
        #expect(resp?.venueInfoURL?.host == "portal.example.com")
        #expect(resp?.secondsRemaining == 3600)
        #expect(resp?.bytesRemaining == 1_048_576)
        #expect(resp?.canExtendSession == true)
    }

    @Test("captive=false（已认证在线）")
    func notCaptive() {
        let json = #"{"captive": false, "seconds-remaining": 86399}"#
        let resp = InternetProbe.parseCaptiveAPI(data: Data(json.utf8))
        #expect(resp?.captive == false)
        #expect(resp?.userPortalURL == nil)
        #expect(resp?.secondsRemaining == 86399)
    }

    @Test("非法输入返回 nil（HTML 响应 / 缺 captive 字段 / 空 data）")
    func invalidInputs() {
        #expect(InternetProbe.parseCaptiveAPI(data: Data("<html>404</html>".utf8)) == nil)
        #expect(InternetProbe.parseCaptiveAPI(data: Data(#"{"ok":1}"#.utf8)) == nil)
        #expect(InternetProbe.parseCaptiveAPI(data: Data()) == nil)
    }

    @Test("user-portal-url 为 javascript: 等危险 scheme 时被丢弃（安全边界）")
    func dangerousSchemeRejected() {
        let json = #"{"captive": true, "user-portal-url": "javascript:alert(1)"}"#
        let resp = InternetProbe.parseCaptiveAPI(data: Data(json.utf8))
        #expect(resp?.captive == true)
        #expect(resp?.userPortalURL == nil)
    }
}

/// HTTP 探测响应分类（纯函数）。
@Suite("外网探测分类")
struct InternetProbeClassificationTests {

    @Test("HTTP 511 → 需网页认证")
    func http511() {
        let state = InternetProbe.classifyHTTPProbe(
            statusCode: 511,
            locationHeader: "http://portal.example.com/login",
            body: "Network Authentication Required"
        )
        guard case .captiveRequired(let url, _) = state else {
            Issue.record("expected captiveRequired, got \(state)")
            return
        }
        #expect(url?.absoluteString == "http://portal.example.com/login")
    }

    @Test("HTTP 302 重定向 → 需网页认证并携带 Location")
    func http302Redirect() {
        let state = InternetProbe.classifyHTTPProbe(
            statusCode: 302,
            locationHeader: "https://wifi.hotel.cn/portal",
            body: ""
        )
        guard case .captiveRequired(let url, _) = state else {
            Issue.record("expected captiveRequired, got \(state)")
            return
        }
        #expect(url?.host == "wifi.hotel.cn")
    }

    @Test("200 + Apple Success 正文 → 外网已通")
    func http200Success() {
        let state = InternetProbe.classifyHTTPProbe(
            statusCode: 200,
            locationHeader: nil,
            body: "<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>"
        )
        #expect(state == .online)
    }

    @Test("200 纯文本 Success（无 HTML 包装）→ 外网已通")
    func http200PlainSuccess() {
        let state = InternetProbe.classifyHTTPProbe(
            statusCode: 200, locationHeader: nil, body: "Success\n"
        )
        #expect(state == .online)
    }

    @Test("200 但正文不是 Apple Success → 被门户注入页拦截")
    func http200InjectedPage() {
        let state = InternetProbe.classifyHTTPProbe(
            statusCode: 200,
            locationHeader: nil,
            body: "<html><script>window.location='https://portal.hotel.cn/login'</script></html>"
        )
        guard case .captiveRequired(let url, _) = state else {
            Issue.record("expected captiveRequired, got \(state)")
            return
        }
        #expect(url?.host == "portal.hotel.cn")
    }

    @Test("其他状态码 → 外网不可达并携带原因")
    func otherStatus() {
        guard case .offline(let reason) = InternetProbe.classifyHTTPProbe(
            statusCode: 503, locationHeader: nil, body: "") else {
            Issue.record("expected offline")
            return
        }
        #expect(reason.contains("503"))
    }

    @Test("Location 为相对路径或非 http(s) scheme 时 portalURL 降级为 nil（但状态仍为需认证）")
    func relativeLocation() {
        let state = InternetProbe.classifyHTTPProbe(
            statusCode: 302, locationHeader: "/portal/login", body: ""
        )
        guard case .captiveRequired(let url, _) = state else {
            Issue.record("expected captiveRequired")
            return
        }
        #expect(url == nil)
    }
}

/// 门户地址解析优先级。
@Suite("认证门户地址解析")
struct PortalURLResolveTests {

    @Test("RFC 8908 user-portal-url 优先于 HTTP 重定向 Location")
    func apiURLWins() {
        let api = CaptiveAPIResponse(
            captive: true,
            userPortalURL: URL(string: "https://api-portal.example.com/login")
        )
        let probeState = CaptivePortalState.captiveRequired(
            portalURL: URL(string: "http://redirect-portal.example.com/login"),
            reason: "test"
        )
        let resolved = InternetProbe.resolvePortalURL(probeState: probeState, apiInfo: api)
        #expect(resolved.host == "api-portal.example.com")
    }

    @Test("无 API 信息时回退到 HTTP Location")
    func fallbackToRedirect() {
        let probeState = CaptivePortalState.captiveRequired(
            portalURL: URL(string: "http://redirect-portal.example.com/login"),
            reason: "test"
        )
        let resolved = InternetProbe.resolvePortalURL(probeState: probeState, apiInfo: nil)
        #expect(resolved.host == "redirect-portal.example.com")
    }

    @Test("完全无线索时兜底到 Apple 探测地址（可在浏览器中稳定唤起认证页）")
    func fallbackToApple() {
        let resolved = InternetProbe.resolvePortalURL(
            probeState: .captiveRequired(portalURL: nil, reason: "test"),
            apiInfo: nil
        )
        #expect(resolved == InternetProbe.appleCaptiveURL)
    }

    @Test("仅 venue-info-url 时默认不用它当登录页（它是介绍页而非认证页）")
    func venueNotUsedByDefault() {
        let api = CaptiveAPIResponse(
            captive: true,
            venueInfoURL: URL(string: "https://info.example.com/welcome")
        )
        let resolved = InternetProbe.resolvePortalURL(
            probeState: .captiveRequired(portalURL: nil, reason: "test"),
            apiInfo: api
        )
        #expect(resolved == InternetProbe.appleCaptiveURL)
    }
}

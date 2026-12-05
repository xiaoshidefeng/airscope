import Foundation

/// 外网与网页认证（Captive Portal）探测结果。
public enum CaptivePortalState: Equatable, Sendable {
    /// 尚未检测，或用户关闭了外网探测。
    case unknown
    /// 外网可达，未被认证门户拦截。
    case online
    /// 需要通过网页完成认证（常见于酒店、机场、咖啡馆等公共 Wi-Fi）。
    case captiveRequired(portalURL: URL?, reason: String)
    /// 外网不可达（无路由、超时、DNS 失败等）。
    case offline(reason: String)

    public var isOnline: Bool { self == .online }

    public var needsLogin: Bool {
        if case .captiveRequired = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .unknown: "未检测"
        case .online: "外网已通"
        case .captiveRequired: "需要网页认证"
        case .offline: "外网不可达"
        }
    }
}

/// RFC 8908 Captive Portal API 响应（由 DHCP Option 114 下发）。
public struct CaptiveAPIResponse: Equatable, Sendable {
    public var captive: Bool
    public var userPortalURL: URL?
    public var venueInfoURL: URL?
    public var secondsRemaining: Int?
    public var bytesRemaining: Int64?
    public var canExtendSession: Bool?

    public init(captive: Bool,
                userPortalURL: URL? = nil,
                venueInfoURL: URL? = nil,
                secondsRemaining: Int? = nil,
                bytesRemaining: Int64? = nil,
                canExtendSession: Bool? = nil) {
        self.captive = captive
        self.userPortalURL = userPortalURL
        self.venueInfoURL = venueInfoURL
        self.secondsRemaining = secondsRemaining
        self.bytesRemaining = bytesRemaining
        self.canExtendSession = canExtendSession
    }
}

/// 单次外网/门户探测完整结果。
public struct InternetProbeResult: Equatable, Sendable {
    public var state: CaptivePortalState
    public var latencyMs: Double?
    public var checkedAt: Date
    public var apiInfo: CaptiveAPIResponse?

    public init(state: CaptivePortalState = .unknown,
                latencyMs: Double? = nil,
                checkedAt: Date = Date(),
                apiInfo: CaptiveAPIResponse? = nil) {
        self.state = state
        self.latencyMs = latencyMs
        self.checkedAt = checkedAt
        self.apiInfo = apiInfo
    }
}

/// 只读外网与网页认证门户探测（零遥测、不上传数据，仅访问标准 Apple 探测地址及本网 DHCP 下发门户 API）。
public enum InternetProbe {

    /// Apple 官方明文探测地址：未认证 Wi-Fi 通常会劫持此 HTTP 请求并重定向到登录页。
    public static let appleCaptiveURL = URL(string: "http://captive.apple.com/hotspot-detect.html")!

    /// 根据 HTTP 响应判定外网与认证门户状态（纯函数，便于单测）。
    public static func classifyHTTPProbe(statusCode: Int,
                                         locationHeader: String?,
                                         body: String) -> CaptivePortalState {
        // 511 Network Authentication Required（RFC 6585）
        if statusCode == 511 {
            let url = locationHeader.flatMap(Self.sanitizedHTTPURL)
            return .captiveRequired(portalURL: url, reason: "网关要求网络认证（HTTP 511）")
        }
        // 3xx 重定向：captive.apple.com 正常绝不会重定向，出现即被门户劫持
        if (300..<400).contains(statusCode) {
            let url = locationHeader.flatMap(Self.sanitizedHTTPURL)
            return .captiveRequired(portalURL: url, reason: "请求被重定向至认证门户（HTTP \(statusCode)）")
        }
        // 200 OK：必须包含 Apple 预期 Success 正文，否则为门户直接注入的 HTML/JS 跳转页
        if statusCode == 200 {
            let lower = body.lowercased()
            if lower.contains("<title>success</title>")
                || lower.trimmingCharacters(in: .whitespacesAndNewlines) == "success" {
                return .online
            }
            let extracted = extractMetaOrJSURL(from: body)
            return .captiveRequired(portalURL: extracted, reason: "网关返回了认证拦截页面")
        }
        return .offline(reason: "探测返回异常状态（HTTP \(statusCode)）")
    }

    /// 解析 RFC 8908 Captive Portal API JSON（`application/captive+json`）。
    public static func parseCaptiveAPI(data: Data) -> CaptiveAPIResponse? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let captive = obj["captive"] as? Bool else {
            return nil
        }
        let portal = (obj["user-portal-url"] as? String).flatMap(Self.sanitizedHTTPURL)
        let venue = (obj["venue-info-url"] as? String).flatMap(Self.sanitizedHTTPURL)
        let seconds = (obj["seconds-remaining"] as? NSNumber)?.intValue
        let bytes = (obj["bytes-remaining"] as? NSNumber)?.int64Value
        let extend = obj["can-extend-session"] as? Bool
        return CaptiveAPIResponse(
            captive: captive,
            userPortalURL: portal,
            venueInfoURL: venue,
            secondsRemaining: seconds,
            bytesRemaining: bytes,
            canExtendSession: extend
        )
    }

    /// 决定用户点击"打开认证页"时最应该打开的浏览器地址。
    /// 优先级：RFC 8908 `user-portal-url` → HTTP 重定向目标 → Apple 探测地址（稳定唤起登录页）。
    /// 注意：不直接打开 RFC 8910 API URL（返回的是 JSON 而非登录网页）。
    public static func resolvePortalURL(probeState: CaptivePortalState,
                                        apiInfo: CaptiveAPIResponse?,
                                        venueFallback: Bool = false) -> URL {
        if let url = apiInfo?.userPortalURL { return url }
        if case .captiveRequired(let url?, _) = probeState { return url }
        if venueFallback, let venue = apiInfo?.venueInfoURL { return venue }
        return appleCaptiveURL
    }

    /// 执行一次只读探测：直连物理网卡（绕过本地 HTTP/SOCKS 代理），不跟随重定向。
    /// - Parameter captiveAPIURL: 若系统 DHCP Option 114 下发了 RFC 8910 地址，会顺带查询其 JSON 状态。
    public static func probe(captiveAPIURL: URL? = nil,
                             timeout: TimeInterval = 4,
                             session customSession: URLSession? = nil) async -> InternetProbeResult {
        let now = Date()
        let delegate = BlockAllRedirectsDelegate()
        let ownSession: URLSession?
        let session: URLSession
        if let customSession {
            ownSession = nil
            session = customSession
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = timeout * 1.5
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            // 绕过本地代理（如 127.0.0.1），直接观测底层 Wi-Fi 真实的认证/出口状态
            config.connectionProxyDictionary = [:]
            let created = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            ownSession = created
            session = created
        }
        defer { ownSession?.invalidateAndCancel() }

        // 1. 可选：查询 RFC 8908 门户 API（若酒店网络下发了 Option 114）
        var apiInfo: CaptiveAPIResponse?
        if let apiURL = captiveAPIURL {
            apiInfo = await fetchCaptiveAPI(url: apiURL, timeout: min(timeout, 3), session: session)
        }

        // 2. 探测标准明文入口以确认实际外网连通性与 RTT
        var request = URLRequest(url: appleCaptiveURL)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("AirScope", forHTTPHeaderField: "User-Agent")

        let started = Date()
        do {
            let (data, response) = try await session.data(for: request)
            let elapsedMs = Date().timeIntervalSince(started) * 1000
            guard let http = response as? HTTPURLResponse else {
                return InternetProbeResult(state: .offline(reason: "非 HTTP 响应"),
                                           latencyMs: nil, checkedAt: now, apiInfo: apiInfo)
            }
            let location = http.value(forHTTPHeaderField: "Location")
            let body = String(data: data.prefix(4096), encoding: .utf8) ?? ""
            var state = classifyHTTPProbe(statusCode: http.statusCode, locationHeader: location, body: body)

            // 若 HTTP 探测没拿到跳转 URL，但 RFC 8908 告知需认证并提供了门户地址，补齐之
            if case .captiveRequired(nil, let reason) = state, let portal = apiInfo?.userPortalURL {
                state = .captiveRequired(portalURL: portal, reason: reason)
            } else if state == .online, let apiInfo, apiInfo.captive {
                state = .captiveRequired(portalURL: apiInfo.userPortalURL, reason: "门户 API 提示需完成网页认证")
            }

            return InternetProbeResult(
                state: state,
                latencyMs: state.isOnline ? elapsedMs : nil,
                checkedAt: now,
                apiInfo: apiInfo
            )
        } catch {
            // 若外网探测失败但 RFC 8908 明确表示处于 captive 状态，按需认证处理
            if let apiInfo, apiInfo.captive {
                return InternetProbeResult(
                    state: .captiveRequired(portalURL: apiInfo.userPortalURL,
                                            reason: "门户 API 提示需完成网页认证"),
                    latencyMs: nil,
                    checkedAt: now,
                    apiInfo: apiInfo
                )
            }
            return InternetProbeResult(
                state: .offline(reason: friendlyNetworkError(error)),
                latencyMs: nil,
                checkedAt: now,
                apiInfo: apiInfo
            )
        }
    }

    private static func fetchCaptiveAPI(url: URL, timeout: TimeInterval, session: URLSession) async -> CaptiveAPIResponse? {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/captive+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return parseCaptiveAPI(data: data)
        } catch {
            return nil
        }
    }

    private static func sanitizedHTTPURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return url
    }

    /// 某些酒店网关返回 200 HTML 内嵌 `url=http://...` 或 `location.href='http://...'`。
    private static func extractMetaOrJSURL(from html: String) -> URL? {
        let pattern = #"https?://[^\s"'<>)]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in regex.matches(in: html, range: range) {
            if let r = Range(match.range, in: html) {
                let candidate = String(html[r])
                if !candidate.lowercased().contains("captive.apple.com"),
                   let url = sanitizedHTTPURL(candidate) {
                    return url
                }
            }
        }
        return nil
    }

    private static func friendlyNetworkError(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: return "本机未接入网络"
            case NSURLErrorTimedOut: return "连接超时（可能被认证门户拦截或上游丢包）"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "DNS 无法解析"
            case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost: return "连接被中断或拒绝"
            default: break
            }
        }
        return error.localizedDescription
    }
}

/// 阻止所有自动重定向，保留原始 3xx 状态码与 Location 响应头供门户识别。
private final class BlockAllRedirectsDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_: URLSession,
                    task _: URLSessionTask,
                    willPerformHTTPRedirection _: HTTPURLResponse,
                    newRequest _: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

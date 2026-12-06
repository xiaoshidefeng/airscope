import Foundation
import Testing
@testable import AirScopeKit

/// 固定响应桩：按请求路径返回预置应答（handler 由每个用例在发请求前设置）。
/// Swift Testing 默认并行执行，涉及静态 handler 的用例统一放进 .serialized 套件。
final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let (status, data) = handler(request)
        let response = HTTPURLResponse(url: url, statusCode: status,
                                       httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }
}

@Suite("TPClient 会话协议", .serialized)
struct TPClientTests {

    private func makeClient(password: String = "test-pass") throws -> TPClient {
        try TPClient(host: "router.test", port: 80, timeout: 2,
                     passwordProvider: { password },
                     session: MockURLProtocol.makeSession())
    }

    private func loginBody() -> Data {
        """
        {"error_code":0,"stok":"a%2Fb+stok%3D","token":"ok"}
        """.data(using: .utf8)!
    }

    /// 请求分类：登录打在裸 baseURL（无 /stok= 路径段），数据请求打在 /stok=<s>/ds。
    /// 不用 url.path —— 裸域名 path 是 "" 而非 "/"，且 path 会解码百分号编码。
    private func isLogin(_ request: URLRequest) -> Bool {
        !(request.url?.absoluteString.contains("/stok=") ?? false)
    }

    // MARK: 登录

    @Test("登录成功：缓存 stok，后续 /ds 请求复用且不二次编码")
    func loginAndReuseStok() async throws {
        MockURLProtocol.handler = { request in
            if self.isLogin(request) {
                return (200, self.loginBody())
            }
            // stok 过前端 decodeURIComponent → encodeURIComponent 往返：
            // decode("a%2Fb+stok%3D") = "a/b+stok="，再 encode 时 + 会编成 %2B
            //（encodeURIComponent 保留集只有 -_.!~*'()），%2F/%3D 保持不变。
            let url = request.url?.absoluteString ?? ""
            let ok = url.contains("/stok=a%2Fb%2Bstok%3D/ds")
            return (ok ? 200 : 500,
                    ok ? Data("{\"error_code\":0,\"hosts_info\":{}}".utf8)
                       : Data("{\"error_code\":-1}".utf8))
        }
        let client = try makeClient()
        try await client.login()
        #expect(await client.isAuthenticated)

        let snap = try await client.fetchSnapshot()
        #expect(snap.onlineHosts.isEmpty) // 空表合法
    }

    @Test("登录被拒：error_code 非 0 → authFailed")
    func loginRejected() async throws {
        MockURLProtocol.handler = { _ in
            (200, Data("{\"error_code\":-1002}".utf8))
        }
        let client = try makeClient()
        do {
            try await client.login()
            Issue.record("login 应抛 authFailed")
        } catch let TPError.authFailed(detail) {
            #expect(detail?.contains("-1002") == true)
        } catch {
            Issue.record("错误类型不符: \(error)")
        }
        #expect(await client.isAuthenticated == false)
    }

    @Test("密码为空：不发请求，直接抛 passwordMissing（本地配置问题，非路由器拒绝）")
    func emptyPassword() async throws {
        MockURLProtocol.handler = { _ in
            Issue.record("密码为空时不应发出登录请求")
            return (500, Data())
        }
        let client = try TPClient(host: "router.test", port: 80, timeout: 2,
                                  passwordProvider: { "" },
                                  session: MockURLProtocol.makeSession())
        await #expect(throws: TPError.passwordMissing) {
            try await client.login()
        }
        #expect(await client.isAuthenticated == false)
    }

    // MARK: 会话过期重放

    @Test("stok 过期（-40401）：自动重登录并重放原请求")
    func expiredSessionReplays() async throws {
        nonisolated(unsafe) var dsRound = 0
        MockURLProtocol.handler = { request in
            if self.isLogin(request) {
                return (200, self.loginBody())
            }
            dsRound += 1
            if dsRound == 1 {
                return (200, Data("{\"error_code\":-40401,\"err_msg\":\"session expired\"}".utf8))
            }
            return (200, Data("{\"error_code\":0,\"hosts_info\":{\"online_host\":[]}}".utf8))
        }
        let client = try makeClient()
        try await client.login()
        let snap = try await client.fetchSnapshot()
        #expect(snap.onlineHosts.isEmpty)
        #expect(dsRound >= 2) // 重放确实发生了
    }

    // MARK: 错误码兼容

    @Test("error_code 为字符串（个别固件）→ 同样识别为 invalidRequest")
    func stringErrorCode() async throws {
        MockURLProtocol.handler = { request in
            self.isLogin(request)
                ? (200, self.loginBody())
                : (200, Data("{\"error_code\":\"-40101\"}".utf8))
        }
        let client = try makeClient()
        try await client.login()
        do {
            _ = try await client.fetchSnapshot()
            Issue.record("应抛 invalidRequest")
        } catch let TPError.invalidRequest(code) {
            #expect(code == -40101)
        } catch {
            Issue.record("错误类型不符: \(error)")
        }
    }

    @Test("未知错误码 → 如实上报原始码（不再笼统归为格式异常）")
    func unknownErrorCode() async throws {
        MockURLProtocol.handler = { request in
            self.isLogin(request)
                ? (200, self.loginBody())
                : (200, Data("{\"error_code\":-50108}".utf8))
        }
        let client = try makeClient()
        try await client.login()
        do {
            _ = try await client.fetchSnapshot()
            Issue.record("应抛 invalidRequest")
        } catch let TPError.invalidRequest(code) {
            #expect(code == -50108)
        } catch {
            Issue.record("错误类型不符: \(error)")
        }
    }

    // MARK: 重定向安全

    @Test("跨主机重定向：不跟随、不成功（session 层或 finalURL 检查任一拦截）")
    func crossHostRedirectBlocked() async throws {
        MockURLProtocol.handler = { _ in
            (302, Data())
        }
        let client = try makeClient()
        do {
            try await client.login()
            Issue.record("重定向响应不应被视为登录成功")
        } catch let TPError.redirected {
            // session 层跟随了重定向，被 NoRedirectDelegate 阻断 ✓
        } catch let TPError.unreachable(msg) {
            // 自定义 URLProtocol 直接把 302 交给上层，非 2xx 拒绝 ✓
            #expect(msg.contains("302"))
        } catch {
            Issue.record("错误类型不符: \(error)")
        }
    }

    // MARK: 构造校验

    @Test("非法主机名：构造即抛错（不再运行到一半崩溃）")
    func invalidHostThrows() {
        #expect(throws: TPError.self) {
            _ = try TPClient(host: "bad host with spaces", passwordProvider: { "x" })
        }
    }
}

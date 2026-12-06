import Foundation

/// TP-Link 客户端错误（对应 Spec §10）。
public enum TPError: Error, Equatable, Sendable {
    case unreachable(String)
    case authFailed(detail: String?)
    /// 没有可用的管理密码（钥匙串里未保存）。这是本地配置问题而非路由器拒绝：不发请求。
    case passwordMissing
    case sessionExpired
    case invalidRequest(code: Int)
    case invalidResponse(String)
    case redirected
}

extension TPError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unreachable(let m):
            "无法连接路由器：\(m)"
        case .authFailed(let detail):
            "登录被拒绝（密码不正确）\(detail.map { "：\($0)" } ?? "")"
        case .passwordMissing:
            "未设置路由器管理密码（钥匙串中没有保存）"
        case .sessionExpired:
            "会话已过期，正在重新登录"
        case .invalidRequest(let code):
            "请求被路由器拒绝（code \(code)）"
        case .invalidResponse(let m):
            "响应格式异常：\(m)"
        case .redirected:
            "请求被重定向（地址可能不是路由器管理页）"
        }
    }
}

/// TL-XDR3010 易展版（stok 协议）HTTP 客户端。
///
/// 只暴露只读请求；唯一的写操作是登录本身（`method:"do", login`），
/// 这是建立只读会话的必要条件。所有数据请求均为 `method:"get"`。
public actor TPClient {

    public let baseURL: URL
    /// 返回明文密码（由上层从 Keychain 提供，客户端绝不持久化）。
    private let passwordProvider: @Sendable () async throws -> String
    private let session: URLSession

    private var stok: String?
    private var cachedDeviceInfo: TPDeviceInfoRaw.Info?

    /// - Throws: 主机名无法构造 URL 时抛 unreachable（调用方应提示检查设置）。
    /// - Parameter session: 测试注入点；nil 时按 timeout 自建会话。
    public init(host: String, port: Int = 80, timeout: TimeInterval = 6,
                passwordProvider: @escaping @Sendable () async throws -> String,
                session: URLSession? = nil) throws {
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = host
        comps.port = port
        guard let url = comps.url, let hostName = url.host(), !hostName.isEmpty else {
            throw TPError.unreachable("无效主机名：\(host)")
        }
        self.baseURL = url
        self.passwordProvider = passwordProvider
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = timeout * 2
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        }
    }

    /// URLSession 持有 delegate 直至显式失效——不失效则旧会话与连接泄漏。
    deinit {
        session.invalidateAndCancel()
    }

    /// error_code 兼容读取：个别固件把该字段回成字符串。
    private static func errorCode(_ root: [String: Any]) -> Int? {
        if let n = root["error_code"] as? Int { return n }
        if let n = root["error_code"] as? Int64 { return Int(n) }
        if let s = root["error_code"] as? String { return Int(s) }
        return nil
    }

    // MARK: - 会话

    /// 登录并缓存 stok。失败抛 authFailed。
    public func login() async throws {
        let password = try await passwordProvider()
        guard !password.isEmpty else { throw TPError.passwordMissing }

        let encoded = TPSecurity.encodePassword(password)
        let body: [String: Any] = ["method": "do", "login": ["password": encoded]]

        let root = try await postRaw(url: baseURL, body: body)
        guard let root else { throw TPError.invalidResponse("登录响应非 JSON") }

        if let code = Self.errorCode(root), code != 0 {
            throw TPError.authFailed(detail: "error_code=\(code)")
        }
        guard let rawStok = root["stok"] as? String, !rawStok.isEmpty else {
            throw TPError.authFailed(detail: "响应中无 stok（密码错误或固件变更）")
        }
        // 前端行为：decodeURIComponent(stok) 后按 JS encodeURIComponent 拼路径
        stok = JSEncoding.encode(JSEncoding.decode(rawStok))
    }

    public func logout() {
        stok = nil
    }

    public var isAuthenticated: Bool { stok != nil }

    private func ensureSession() async throws {
        if stok == nil { try await login() }
    }

    // MARK: - 只读查询

    /// 合并快照：在线设备 + WAN + 无线（单次 /ds 请求）。
    public func fetchSnapshot() async throws -> TPSnapshot {
        let body: [String: Any] = [
            "method": "get",
            "hosts_info": ["table": "online_host"],
            "network": ["name": ["wan_status"]],
            "wireless": ["name": ["wlan_host_2g", "wlan_host_5g", "wlan_bs"]],
        ]
        let root = try await authenticatedPost(body: body)
        let online = TPDecode.flattenHosts(
            decodeSub(TPOnlineHostsRaw.self, from: root, key: "hosts_info")?.hostsInfo?.onlineHost
        )
        return TPSnapshot(
            onlineHosts: online,
            wan: decodeSub(TPWanRaw.self, from: root, key: "network"),
            wireless: decodeSub(TPWirelessRaw.self, from: root, key: "wireless")
        )
    }

    /// 全部已知设备（含离线）+ 易展节点。
    public func fetchAllHosts() async throws -> [TPHostRaw] {
        let body: [String: Any] = [
            "method": "get",
            "hosts_info": ["table": "host_info", "name": "cap_host_num"],
            "network": ["name": "iface_mac"],
            "hyfi": ["table": ["connected_ext"]],
        ]
        let root = try await authenticatedPost(body: body)
        let page = decodeSub(TPHostsPageRaw.self, from: root, key: "hosts_info")
        return TPDecode.flattenHosts(page?.hostsInfo?.hostInfo)
    }

    /// 路由器自身信息（缓存，force 强制刷新）。
    public func fetchDeviceInfo(force: Bool = false) async throws -> TPDeviceInfoRaw.Info {
        if !force, let cached = cachedDeviceInfo { return cached }
        let body: [String: Any] = ["method": "get", "device_info": ["name": "info"]]
        let root = try await authenticatedPost(body: body)
        guard let info = decodeSub(TPDeviceInfoRaw.self, from: root, key: "device_info")?.deviceInfo?.info else {
            throw TPError.invalidResponse("device_info 缺失")
        }
        cachedDeviceInfo = info
        return info
    }

    /// 调试用：发送原始 /ds 请求并返回原始响应文本（绝不包含密码）。
    /// 刻意不做 -40401 重放——stok 过期直接报错，避免调试路径掩盖会话状态。
    public func debugPost(_ body: [String: Any]) async throws -> String {
        try await ensureSession()
        var request = URLRequest(url: try dsURL())
        request.httpMethod = "POST"
        request.timeoutInterval = 6
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await session.data(for: request)
        return String(data: data, encoding: .utf8) ?? "<binary>"
    }

    // MARK: - HTTP 基础

    /// 带 stok 的 /ds 请求；-40401 时静默重登录一次后重放。
    private func authenticatedPost(body: [String: Any]) async throws -> [String: Any] {
        try await ensureSession()
        var root = try await postRaw(url: try dsURL(), body: body)

        if let code = root.flatMap(Self.errorCode), code == -40401 {
            stok = nil
            try await login()
            root = try await postRaw(url: try dsURL(), body: body)
        }

        guard let root else { throw TPError.invalidResponse("响应非 JSON") }
        let code = Self.errorCode(root) ?? 0
        guard code == 0 else { throw mapDsError(code) }
        return root
    }

    /// stok 已是 JS encodeURIComponent 形态，直接拼字符串（不能用
    /// appendingPathComponent / URLComponents.path —— 它们会把已编码的 % 再编成 %25）。
    private func dsURL() throws -> URL {
        guard let stok else { throw TPError.sessionExpired }
        guard let url = URL(string: "\(baseURL)/stok=\(stok)/ds") else {
            throw TPError.invalidResponse("stok 含非法字符，无法构造请求")
        }
        return url
    }

    private func mapDsError(_ code: Int) -> TPError {
        switch code {
        case -40401: return .sessionExpired
        case -40101: return .invalidRequest(code: code)
        // 未知错误码：是路由器明确拒绝了请求，如实上报原始码而非笼统"格式异常"
        default: return .invalidRequest(code: code)
        }
    }

    /// 发送 JSON POST；返回解析后的根对象（非 JSON 时为 nil）。
    private func postRaw(url: URL, body: [String: Any]) async throws -> [String: Any]? {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 6
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let finalURL = response.url, finalURL.host != baseURL.host {
            throw TPError.redirected
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw TPError.unreachable("HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1) @ \(url.path)")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            // 保留诊断信息：HTML 报错页/ captive portal 之类不再是黑箱
            let snippet = String(data: data.prefix(200), encoding: .utf8) ?? "<binary>"
            NSLog("AirScope TP: 非 JSON 响应 @ %@: %@", url.path as NSString, snippet as NSString)
            return nil
        }
        return root
    }
}

/// 阻止跨主机重定向（Spec 安全红线）。
final class NoRedirectDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    func urlSession(_: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        _ = task; _ = response
        if let host = request.url?.host, host == task.originalRequest?.url?.host {
            completionHandler(request) // 同主机放行
        } else {
            completionHandler(nil)     // 跨主机阻断
        }
    }
}

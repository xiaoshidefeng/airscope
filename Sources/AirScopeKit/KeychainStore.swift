import Foundation
import Security

/// macOS Keychain 封装：路由器管理密码的唯一持久位置。
/// 禁止以任何其他形式存储（UserDefaults/SQLite/日志）。
public enum KeychainStore: Sendable {

    static let service = "com.airscope.app"
    static let account = "router-password"

    public enum KeychainError: Error, CustomStringConvertible, Sendable {
        case unhandled(OSStatus)
        public var description: String {
            switch self {
            case .unhandled(let s):
                if s == errSecDuplicateItem {
                    return "Keychain 已存在旧版本写入的不可访问条目（重新打包后签名变化所致）。" +
                        "请在『钥匙串访问』中删除 com.airscope.app 的 router-password 条目后重试，" +
                        "或运行：security delete-generic-password -s com.airscope.app"
                }
                if s == errSecInteractionNotAllowed {
                    return "Keychain 拒绝本 App 访问（条目属于其他签名的旧版本）。" +
                        "请删除旧条目后重新保存密码。"
                }
                return "Keychain 操作失败 (OSStatus \(s))"
            }
        }
    }

    /// 基础查询（service/account 定位条目）。
    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public static func save(password: String) throws {
        let data = Data(password.utf8)
        let update = SecItemUpdate(baseQuery() as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        guard update != errSecSuccess else { return }
        // 条目不存在，或 ACL 不信任当前二进制（ad-hoc 重签后）→ 删旧建新
        var add = baseQuery()
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemDelete(deleteQuery() as CFDictionary)
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.unhandled(status) }
    }

    /// 读取结果。必须区分「没存过」和「存了但当前二进制读不了」：
    /// 两者的修复动作不同，也都不该被笼统当成"密码为空"去盲目重试。
    public enum ReadResult: Sendable, Equatable {
        case password(String)
        /// 钥匙串里没有这个条目（从未保存，或已被删除）。
        case notFound
        /// 条目存在，但 ACL 不信任当前签名的 App 且不允许弹授权框（重新打包后常见）。
        case accessDenied(OSStatus)
        /// 其他失败（钥匙串被锁、内容无法解码等）。
        case failed(OSStatus)

        /// 按 `SecItemCopyMatching` 的状态码归类（不依赖真实钥匙串，可单测）。
        static func status(_ status: OSStatus) -> ReadResult {
            switch status {
            case errSecItemNotFound: .notFound
            case errSecInteractionNotAllowed, errSecAuthFailed: .accessDenied(status)
            default: .failed(status)
            }
        }
    }

    public static func read() -> ReadResult {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return ReadResult.status(status) }
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
            return .failed(errSecDecode)
        }
        return .password(password)
    }

    public static func load() -> String? {
        if case .password(let password) = read() { return password }
        return nil
    }

    public static func delete() {
        SecItemDelete(deleteQuery() as CFDictionary)
    }

    private static func deleteQuery() -> [String: Any] {
        var query = baseQuery()
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        return query
    }
}

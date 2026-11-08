import Foundation
import Security

/// macOS Keychain 封装：路由器管理密码的唯一持久位置。
/// 禁止以任何其他形式存储（UserDefaults/SQLite/日志）。
public enum KeychainStore: Sendable {

    static let service = "com.airscope.app"
    static let account = "router-password"

    public enum KeychainError: Error, CustomStringConvertible {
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

    public static func load() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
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

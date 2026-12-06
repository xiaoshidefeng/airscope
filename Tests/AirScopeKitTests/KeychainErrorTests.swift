import Foundation
import Testing
@testable import AirScopeKit

/// KeychainStore 本体依赖真实钥匙串（CI 环境不可靠），这里只测错误文案层与状态码归类。
@Suite("KeychainStore 错误文案")
struct KeychainErrorTests {

    @Test("errSecDuplicateItem / errSecInteractionNotAllowed 有可操作的修复指引")
    func actionableMessages() {
        let dup = KeychainStore.KeychainError.unhandled(errSecDuplicateItem).description
        #expect(dup.contains("钥匙串访问"))
        #expect(dup.contains("security delete-generic-password"))

        let denied = KeychainStore.KeychainError.unhandled(errSecInteractionNotAllowed).description
        #expect(denied.contains("删除旧条目"))

        let generic = KeychainStore.KeychainError.unhandled(-25300).description
        #expect(generic.contains("-25300"))
    }

    @Test("读取结果按状态码归类：未保存 ≠ 被拒绝，两者修复动作不同")
    func readResultByStatus() {
        #expect(KeychainStore.ReadResult.status(errSecItemNotFound) == .notFound)
        #expect(KeychainStore.ReadResult.status(errSecInteractionNotAllowed) == .accessDenied(errSecInteractionNotAllowed))
        #expect(KeychainStore.ReadResult.status(errSecAuthFailed) == .accessDenied(errSecAuthFailed))
        #expect(KeychainStore.ReadResult.status(errSecInteractionNotAllowed) != .notFound)
        guard case .failed(let status) = KeychainStore.ReadResult.status(errSecDecode) else {
            Issue.record("其他失败应归为 failed")
            return
        }
        #expect(status == errSecDecode)
    }
}

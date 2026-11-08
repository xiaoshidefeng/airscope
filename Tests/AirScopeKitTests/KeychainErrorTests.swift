import Foundation
import Testing
@testable import AirScopeKit

/// KeychainStore 本体依赖真实钥匙串（CI 环境不可靠），这里只测错误文案层。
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
}

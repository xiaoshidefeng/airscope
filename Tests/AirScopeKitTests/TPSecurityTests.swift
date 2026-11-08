import Testing
@testable import AirScopeKit

/// securityEncode 黄金向量：来自 JS 原版实现运行结果（node）与真机抓包比对。
/// 真实密码的向量只存在于本地 raw/ 样例（gitignored），绝不入库。
@Suite("TPSecurity")
struct TPSecurityTests {

    @Test("node 基准向量")
    func nodeVectors() {
        #expect(TPSecurity.encodePassword("AirScope-Demo-2026") == "42wiBwWUJKr4wDD7VQ")
        #expect(TPSecurity.encodePassword("admin") == "WaQ7xbhc9TefbwK")
        #expect(TPSecurity.encodePassword("p@ssw0rd!2024") == "xlVQ3giBVAx0VwK")
        #expect(TPSecurity.encodePassword("") == "tyWcQbhc9TefbwK")
    }

    @Test("参数顺序对称性（XOR 对称）")
    func symmetric() {
        #expect(TPSecurity.securityEncode("AirScope-Demo-2026", TPSecurity.salt, table: TPSecurity.table)
                == TPSecurity.securityEncode(TPSecurity.salt, "AirScope-Demo-2026", table: TPSecurity.table))
    }

    @Test("输出长度 = max(len(a), len(b))")
    func length() {
        #expect(TPSecurity.encodePassword("a").count == 15)
        #expect(TPSecurity.encodePassword(String(repeating: "x", count: 40)).count == 40)
    }
}

@Suite("JSEncoding")
struct JSEncodingTests {

    @Test("与 JS encodeURIComponent 一致")
    func jsCompat() {
        #expect(JSEncoding.encode("abc123") == "abc123")
        #expect(JSEncoding.encode("a b&c") == "a%20b%26c")
        #expect(JSEncoding.encode("!~*'()") == "!~*'()")      // JS 不编码
        #expect(JSEncoding.encode("-_.") == "-_.")
        #expect(JSEncoding.encode("+=") == "%2B%3D")
        #expect(JSEncoding.encode("中") == "%E4%B8%AD")
        #expect(JSEncoding.encode("TP-LINK_CW") == "TP-LINK_CW")
    }

    @Test("stok 往返（脱敏形态样例）")
    func stokRoundTrip() {
        // 形态与真机 stok 一致（值已脱敏）
        let raw = "%7C%21Aa1%2BBb2%3ECc3%2CDd4%2E%3E5%2AE%5D%5BEF6%3E789i"
        let decoded = JSEncoding.decode(raw)
        #expect(decoded == "|!Aa1+Bb2>Cc3,Dd4.>5*E][EF6>789i")
        // 前端行为：decode → JS encode 后 `!` `.` `*` 保持裸字符
        #expect(JSEncoding.encode(decoded) == "%7C!Aa1%2BBb2%3ECc3%2CDd4.%3E5*E%5D%5BEF6%3E789i")
    }
}

@Suite("MACAddress")
struct MACAddressTests {

    @Test("归一化")
    func normalize() {
        #expect(MACAddress("DE-Ad-bE-ef-CA-fe")?.raw == "deadbeefcafe")
        #expect(MACAddress("de:ad:be:ef:ca:fe")?.display == "de:ad:be:ef:ca:fe")
        #expect(MACAddress("invalid") == nil)
        #expect(MACAddress("00-00-00-00-00") == nil)
    }

    @Test("随机化 MAC 判定（本地管理位 = 第二位 hex 为 2/6/A/E）")
    func randomized() {
        #expect(MACAddress("06-11-22-33-44-55")?.isRandomized == true)
        #expect(MACAddress("8a-bb-cc-dd-ee-ff")?.isRandomized == true)
        #expect(MACAddress("68-11-22-33-44-55")?.isRandomized == false)
        #expect(MACAddress("f0-18-22-33-44-55")?.isRandomized == false)
    }
}

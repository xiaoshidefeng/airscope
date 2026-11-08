import Foundation

/// TP-Link 密码混淆编码（securityEncode）的 Swift 移植。
///
/// 算法与常量提取自 TL-XDR3010 易展版 fw 1.0.2 的 `/web-static/dynaform/class.js`，
/// 与运行时实现逐字节一致。XOR 对称性使得 (常量, 密码) 与 (密码, 常量) 两种参数顺序
/// 产生相同输出。这不是加密，只是混淆——安全性不依赖它。
public enum TPSecurity: Sendable {

    /// 固定盐常量（前端 orgAuthPwd 的第一参数）。
    static let salt = "RDpbLfCPsJZ7fiv"

    /// 275 字符固定字母表（前端 orgAuthPwd 的第三参数）。
    static let table =
        "yLwVl0zKqws7LgKPRQ84Mdt708T1qQ3Ha7xv3H7NyU84p21BriUWBU43odz3iP4rBL3cD02KZciXTysVXiV8ngg6vL48rPJyAUw0HurW20xqxv9aYb4M9wK1Ae0wlro510qXeU07kV57fQMc8L6aLgMLwygtc0F10a0Dg70TOoouyFhdysuRMO51yY5ZlOZZLEal1h0t9YQW0Ko7oBwmCAHoic4HYbUyVeU3sfQ1xtXcPcf1aT303wAQhv66qzW"

    /// 将管理密码编码为登录请求所需的形态。
    public static func encodePassword(_ password: String) -> String {
        securityEncode(salt, password, table: table)
    }

    /// JS 原版逐语义移植（charCodeAt = UTF-16 码元）。
    public static func securityEncode(_ a: String, _ b: String, table: String) -> String {
        let ua = Array(a.utf16), ub = Array(b.utf16), ut = Array(table.utf16)
        guard !ut.isEmpty else { return "" }
        let f = max(ua.count, ub.count)
        var out = [UInt16]()
        out.reserveCapacity(f)
        for p in 0..<f {
            var l: UInt32 = 187, n: UInt32 = 187
            if p >= ua.count {
                if p < ub.count { n = UInt32(ub[p]) }
            } else if p >= ub.count {
                l = UInt32(ua[p])
            } else {
                l = UInt32(ua[p]); n = UInt32(ub[p])
            }
            out.append(ut[Int((l ^ n) % UInt32(ut.count))])
        }
        return String(decoding: out, as: UTF16.self)
    }
}

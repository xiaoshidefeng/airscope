import Foundation

/// 与 JavaScript `encodeURIComponent` 完全一致的百分号编码。
///
/// Swift 的 `URLComponents` 默认允许集与 JS 不同（JS 不编码 `! ~ * ' ( )`），
/// 路由器前端按 JS 规则构造 stok 路径，这里必须逐字符复刻。
public enum JSEncoding: Sendable {

    /// JS encodeURIComponent 的不编码字符集。
    static let unreserved: Set<UInt16> = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()".utf16
    )

    public static func encode(_ s: String) -> String {
        var out = String()
        out.reserveCapacity(s.utf16.count)
        let units = Array(s.utf16)
        var i = 0
        while i < units.count {
            let u = units[i]
            // ASCII：直接判允许集
            if u < 0x80 {
                if unreserved.contains(u) {
                    out.unicodeScalars.append(Unicode.Scalar(u)!)
                } else {
                    out += percent(byte: UInt8(u))
                }
                i += 1
                continue
            }
            // 非 ASCII：还原标量（含代理对）后按 UTF-8 百分号编码
            var scalar: Unicode.Scalar?
            if UTF16.isLeadSurrogate(u), i + 1 < units.count, UTF16.isTrailSurrogate(units[i + 1]) {
                scalar = String(decoding: [u, units[i + 1]], as: UTF16.self).unicodeScalars.first
                i += 2
            } else {
                scalar = Unicode.Scalar(u)
                i += 1
            }
            guard let sc = scalar else { continue }
            for byte in String(Character(sc)).utf8 {
                out += percent(byte: byte)
            }
        }
        return out
    }

    /// 解码 URL 编码字符串（hostname / ssid / stok 用），失败时原样返回。
    public static func decode(_ s: String) -> String {
        s.removingPercentEncoding ?? s
    }

    private static func percent(byte: UInt8) -> String {
        let hex = "0123456789ABCDEF"
        let hi = Int(byte >> 4), lo = Int(byte & 0x0F)
        return "%\(hex[hex.index(hex.startIndex, offsetBy: hi)])\(hex[hex.index(hex.startIndex, offsetBy: lo)])"
    }
}

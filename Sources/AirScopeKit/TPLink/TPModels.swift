import Foundation

// MARK: - /ds 原始响应模型（wire format，字段名与固件一一对应）

/// hosts_info 表条目的原始形态。真实响应中每台设备包裹在
/// `{"host_info_<n>": {...}}` 的单键对象里，动态键在解码层拍平。
public struct TPHostRaw: Decodable, Sendable {
    public let mac: String
    public let ip: String?
    public let hostname: String?
    public let type: String?          // 0 有线 / 1 主人WiFi / 2 访客WiFi
    public let wifiMode: String?      // 0 = 2.4G / 1 = 5G（字段名 wifi_mode）
    public let parentMac: String?
    public let isMesh: String?
    public let upSpeed: String?       // B/s
    public let downSpeed: String?     // B/s
    public let upLimit: String?
    public let downLimit: String?
    public let blocked: String?
    public let isCurHost: String?
    public let ssid: String?

    enum CodingKeys: String, CodingKey {
        case mac, ip, hostname, type, ssid
        case wifiMode = "wifi_mode"
        case parentMac = "parent_mac"
        case isMesh = "is_mesh"
        case upSpeed = "up_speed"
        case downSpeed = "down_speed"
        case upLimit = "up_limit"
        case downLimit = "down_limit"
        case blocked
        case isCurHost = "is_cur_host"
    }
}

/// 设备管理页的合并查询响应（host_info + iface_mac + connected_ext）。
public struct TPHostsPageRaw: Decodable, Sendable {
    public struct HostsInfo: Decodable, Sendable {
        /// 宽松形态：每个元素是 { "host_info_N": {...} } 的单键对象，
        /// 逐条在 flattenHosts 里解析——单条坏数据跳过，不拖垮整表。
        public let hostInfo: [JSONValue]?
        /// 实测形态：{"host_num":6,"guest_num":0}
        public let capHostNum: CapHostNum?
        enum CodingKeys: String, CodingKey {
            case hostInfo = "host_info"
            case capHostNum = "cap_host_num"
        }
    }
    public struct CapHostNum: Decodable, Sendable {
        public let hostNum: Int?
        public let guestNum: Int?
        enum CodingKeys: String, CodingKey {
            case hostNum = "host_num"
            case guestNum = "guest_num"
        }
    }
    public let hostsInfo: HostsInfo?
    public let network: [String: JSONValue]?
    public let hyfi: [String: JSONValue]?
    enum CodingKeys: String, CodingKey {
        case hostsInfo = "hosts_info"
        case network, hyfi
    }
}

/// online_host 查询响应。
public struct TPOnlineHostsRaw: Decodable, Sendable {
    public let hostsInfo: HostsInfo?
    enum CodingKeys: String, CodingKey { case hostsInfo = "hosts_info" }
    public struct HostsInfo: Decodable, Sendable {
        /// 宽松形态：逐条在 flattenHosts 里解析——单条坏数据跳过，不拖垮整表。
        public let onlineHost: [JSONValue]?
        enum CodingKeys: String, CodingKey { case onlineHost = "online_host" }
    }
}

/// device_info 查询响应（整根解码；结构为 device_info → info → 字段）。
public struct TPDeviceInfoRaw: Decodable, Sendable {
    public let deviceInfo: DeviceInfo?
    enum CodingKeys: String, CodingKey { case deviceInfo = "device_info" }
    public struct DeviceInfo: Decodable, Sendable {
        public let info: Info?
    }
    public struct Info: Decodable, Sendable {
        public let deviceName: String?
        public let deviceModel: String?
        public let deviceInfo: String?
        public let hwVersion: String?
        public let swVersion: String?
        public let domainName: String?
        enum CodingKeys: String, CodingKey {
            case deviceName = "device_name"
            case deviceModel = "device_model"
            case deviceInfo = "device_info"
            case hwVersion = "hw_version"
            case swVersion = "sw_version"
            case domainName = "domain_name"
        }
    }
}

/// WAN 状态查询响应（整根解码，network 为域键）。
public struct TPWanRaw: Decodable, Sendable {
    public let network: Network?
    public struct Network: Decodable, Sendable {
        public let wanStatus: WanStatus?
        public let wanStatus2: WanStatus?
        enum CodingKeys: String, CodingKey {
            case wanStatus = "wan_status"
            case wanStatus2 = "wan_status_2"
        }
    }
    public struct WanStatus: Decodable, Sendable {
        public let ipaddr: String?
        public let gateway: String?
        public let priDns: String?
        public let proto: String?
        public let linkStatus: Int?
        public let phyStatus: Int?
        public let upTime: Int64?
        public let upSpeed: Int64?     // ⚠️ 单位 KB/s（见 api-catalog 注记）
        public let downSpeed: Int64?
        enum CodingKeys: String, CodingKey {
            case ipaddr, gateway, proto
            case priDns = "pri_dns"
            case linkStatus = "link_status"
            case phyStatus = "phy_status"
            case upTime = "up_time"
            case upSpeed = "up_speed"
            case downSpeed = "down_speed"
        }
    }
}

/// wireless 查询响应（整根解码，wireless 为域键）。
public struct TPWirelessRaw: Decodable, Sendable {
    public let wireless: Wireless?
    public struct Wireless: Decodable, Sendable {
        public let wlanHost2g: Band?
        public let wlanHost5g: Band?
        public let wlanBs: BasicSet?
        enum CodingKeys: String, CodingKey {
            case wlanHost2g = "wlan_host_2g"
            case wlanHost5g = "wlan_host_5g"
            case wlanBs = "wlan_bs"
        }
    }
    public struct Band: Decodable, Sendable {
        public let enable: String?
        public let ssid: String?
        public let channel: String?     // "0" = auto
        public let bandwidth: String?
        public let mode: String?
        public let power: String?
    }
    /// 易展统一 SSID。**key 字段（WiFi 密码）解析后立即丢弃，绝不出现在模型中。**
    public struct BasicSet: Decodable, Sendable {
        public let wifiEnable: String?
        public let ssid: String?
        enum CodingKeys: String, CodingKey {
            case wifiEnable = "wifi_enable"
            case ssid
        }
    }
}

/// hyfi.connected_ext 查询响应（易展子节点）。
public struct TPHyfiRaw: Decodable, Sendable {
    public let connectedExt: [JSONValue]?
    enum CodingKeys: String, CodingKey { case connectedExt = "connected_ext" }
}

// MARK: - 宽松 JSON 值（结构未知字段占位）

public enum JSONValue: Decodable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let d = try? c.decode(Double.self) { self = .number(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { self = .null }
    }

    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }

    /// 回到 JSONSerialization 世界（用于把宽松条目再喂给严格 Decodable）。
    public var anyValue: Any {
        switch self {
        case .string(let s): return s
        case .number(let d): return d
        case .bool(let b): return b
        case .null: return NSNull()
        case .array(let a): return a.map(\.anyValue)
        case .object(let o): return o.mapValues(\.anyValue)
        }
    }

    public var objectValue: [String: Any]? {
        if case .object(let o) = self { return o.mapValues(\.anyValue) }
        return nil
    }
}

// MARK: - 合并快照（一次 /ds 请求的产物）

/// AirScope 轮询用的合并快照：设备 + WAN + 无线，一次请求全部拿到。
public struct TPSnapshot: Sendable {
    public var onlineHosts: [TPHostRaw]
    public var wan: TPWanRaw?
    public var wireless: TPWirelessRaw?
}

// MARK: - 解码辅助

enum TPDecode {
    /// 把 hosts 表（[JSONValue]，每元素 { "host_info_N": {...} }）拍平为 [TPHostRaw]。
    /// 取每元素首值，丢弃动态键名；**单条坏数据跳过并记录**，不影响其余设备。
    static func flattenHosts(_ wrapped: [JSONValue]?) -> [TPHostRaw] {
        guard let wrapped else { return [] }
        var out: [TPHostRaw] = []
        out.reserveCapacity(wrapped.count)
        for entry in wrapped {
            // 元素形态：{ "host_info_N": {…} } —— 取首值丢掉动态键名
            guard let obj = entry.objectValue?.values.first as? [String: Any], !obj.isEmpty else {
                NSLog("AirScope TP: 跳过无法解析的 host 条目（非对象形态）")
                continue
            }
            guard let data = try? JSONSerialization.data(withJSONObject: obj),
                  let host = try? JSONDecoder().decode(TPHostRaw.self, from: data) else {
                NSLog("AirScope TP: 跳过无法解析的 host 条目（缺少/类型异常字段）")
                continue
            }
            out.append(host)
        }
        return out
    }
}

/// 把 /ds 根对象整体解码为某个域的包装类型（各类型自带 CodingKeys 指向自己的域）。
/// key 仅用于存在性快查。
func decodeSub<T: Decodable>(_ type: T.Type, from root: [String: Any], key: String) -> T? {
    guard root[key] != nil else { return nil }
    guard let data = try? JSONSerialization.data(withJSONObject: root) else { return nil }
    return try? JSONDecoder().decode(T.self, from: data)
}

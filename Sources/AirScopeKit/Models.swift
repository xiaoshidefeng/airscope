import Foundation

// MARK: - 基础值类型

/// 归一化 MAC 地址（小写十六进制），网络内设备主键。
public struct MACAddress: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let raw: String

    public init?(_ raw: String) {
        let hex = raw.lowercased().replacingOccurrences(
            of: "[-\\s:]", with: "", options: .regularExpression)
        guard hex.count == 12, hex.allSatisfy(\.isHexDigit) else { return nil }
        self.raw = hex
    }

    /// 冒号分隔显示形态（aa:bb:cc:dd:ee:ff）。
    public var display: String {
        var pairs: [String] = []
        var i = raw.startIndex
        while i < raw.endIndex {
            let next = raw.index(i, offsetBy: 2)
            pairs.append(String(raw[i..<next]))
            i = next
        }
        return pairs.joined(separator: ":")
    }

    /// 是否为本地管理（随机化）地址 —— 跨网络不可作稳定身份。
    public var isRandomized: Bool {
        guard let first = Int(raw.prefix(2), radix: 16) else { return false }
        return (first & 0b10) != 0
    }

    public static func < (l: MACAddress, r: MACAddress) -> Bool { l.raw < r.raw }
    public var description: String { display }
}

public enum ConnectionType: String, Codable, Sendable {
    case wired
    case wifiMain
    case wifiGuest
    case unknown
}

public enum WiFiBand: String, Codable, Sendable {
    case band2G4 = "2.4GHz"
    case band5G = "5GHz"
    case band6G = "6GHz"
}

public enum DeviceKind: String, Codable, CaseIterable, Sendable {
    case computer, phone, tablet, television, gamingConsole, iot, router, unknown
}

// MARK: - 统一设备模型（品牌无关）

public struct NetworkDevice: Identifiable, Hashable, Sendable {
    public let mac: MACAddress
    public var id: String { mac.raw }

    public var ip: String?
    public var hostname: String?
    public var connectionType: ConnectionType
    public var wifiBand: WiFiBand?
    /// 所连 AP / 易展节点 MAC（单机 = 路由器自身）。
    public var parentMAC: MACAddress?
    /// 实时速率（B/s），nil = 路由器不支持。
    public var uploadSpeed: Int64?
    public var downloadSpeed: Int64?
    public var isCurrentHost: Bool
    public var isMeshNode: Bool
    public var isBlocked: Bool
    /// 在线状态（由在线表/路由器状态推导）。
    public var isOnline: Bool
}

// MARK: - 路由器信息

public struct RouterInfo: Hashable, Sendable {
    public var host: String
    public var vendor: String
    public var model: String?
    public var hardwareVersion: String?
    public var firmwareVersion: String?
}

public struct RouterStatus: Sendable, Equatable {
    /// WAN 实时速率（B/s）。TP-Link 源头为 KB/s，Adapter 已归一化为 B/s。
    public var wanUploadBps: Int64?
    public var wanDownloadBps: Int64?
    public var wanConnected: Bool = false
    public var wanIP: String?
    public var wanProto: String?
    public var uptimeSeconds: Int64?

    public var wifi: WiFiInfo?

    public init() {}
}

public struct WiFiInfo: Sendable, Equatable {
    public struct Radio: Sendable, Equatable {
        public var band: WiFiBand
        public var enabled: Bool
        public var ssid: String?
        /// 0 = 自动
        public var channel: Int?
        public var bandwidth: String?
    }
    public var radios: [Radio]
    /// 易展统一 SSID（有线中继/易展打包网络时显示的主名）。
    public var unifiedSSID: String?
}

/// 能力探测结果：UI 只展示为 true 的能力。
public struct RouterCapabilities: Sendable {
    public var deviceDiscovery = false
    public var onlineOnlyList = false
    public var perDeviceTraffic = false
    public var globalTraffic = false
    public var wifiInfo = false
    public var signalStrength = false
    public var meshTopology = false
    public var routerInfo = false

    public init() {}
}

// MARK: - 适配器协议

/// 统一路由器接口。所有品牌实现隔离在各自目录，业务逻辑只见此协议。
public protocol RouterAdapter: Sendable {
    /// 建立会话并返回路由器信息；失败抛错。
    func connect() async throws -> RouterInfo
    func disconnect() async

    /// 当前在线设备。
    func fetchOnlineDevices() async throws -> [NetworkDevice]
    /// 全部已知设备（含离线；不支持时返回在线列表）。
    func fetchAllKnownDevices() async throws -> [NetworkDevice]
    /// 路由器全局状态（WAN 速率/连接 + WiFi）。
    func fetchRouterStatus() async throws -> RouterStatus

    var capabilities: RouterCapabilities { get async }
}

public extension RouterAdapter {
    /// 默认实现：单次合并查询（在线设备 + 状态），减少请求数。
    func fetchOnlineDevices() async throws -> [NetworkDevice] {
        try await fetchAllKnownDevices().filter(\.isOnline)
    }
}

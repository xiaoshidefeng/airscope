import Foundation
import os

/// 可信 Mock：模拟一台双频路由器与 10 台设备（随机 MAC 的手机/Mac/IoT/PS5 等），
/// 设备随机上下线、速率自然波动。UI 开发与离线测试专用，绝不参与生产数据。
public final class MockRouterAdapter: RouterAdapter, @unchecked Sendable {

    private struct MockDevice: Sendable {
        let mac: MACAddress
        let hostname: String
        let kind: DeviceKind
        let connectionType: ConnectionType
        let band: WiFiBand?
        let baseDown: Int64
        var online: Bool
        var down: Int64
        var up: Int64
    }

    private struct State {
        var devices: [MockDevice]
        var connected = false
        var tick = 0
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: State(devices: MockRouterAdapter.makeDevices()))

    public init() {}

    private static func makeDevices() -> [MockDevice] {
        func mac(_ s: String) -> MACAddress { MACAddress(s)! }
        return [
            .init(mac: mac("a4:83:e7:aa:11:01"), hostname: "MacBook-Pro", kind: .computer,
                  connectionType: .wifiMain, band: .band5G, baseDown: 2_400_000, online: true, down: 0, up: 0),
            .init(mac: mac("f0:18:98:bb:22:02"), hostname: "iPhone-15", kind: .phone,
                  connectionType: .wifiMain, band: .band5G, baseDown: 1_800_000, online: true, down: 0, up: 0),
            .init(mac: mac("06:11:22:33:44:55"), hostname: "", kind: .phone,
                  connectionType: .wifiMain, band: .band2G4, baseDown: 300_000, online: true, down: 0, up: 0),
            .init(mac: mac("dc:a6:32:cc:33:04"), hostname: "raspberrypi", kind: .iot,
                  connectionType: .wired, band: nil, baseDown: 90_000, online: true, down: 0, up: 0),
            .init(mac: mac("00:1a:2b:dd:44:05"), hostname: "PS5-Pro", kind: .gamingConsole,
                  connectionType: .wifiMain, band: .band5G, baseDown: 8_500_000, online: true, down: 0, up: 0),
            .init(mac: mac("3c:22:fb:ee:55:06"), hostname: "Xiaomi-Plug", kind: .iot,
                  connectionType: .wifiMain, band: .band2G4, baseDown: 4_000, online: true, down: 0, up: 0),
            .init(mac: mac("50:02:91:ff:66:07"), hostname: "Living-TV", kind: .television,
                  connectionType: .wired, band: nil, baseDown: 12_000_000, online: true, down: 0, up: 0),
            .init(mac: mac("8c:85:90:ab:77:08"), hostname: "iPad-Air", kind: .tablet,
                  connectionType: .wifiGuest, band: .band2G4, baseDown: 600_000, online: false, down: 0, up: 0),
            .init(mac: mac("b8:27:eb:cd:88:09"), hostname: "old-desktop", kind: .computer,
                  connectionType: .wired, band: nil, baseDown: 0, online: false, down: 0, up: 0),
            .init(mac: mac("d8:3a:dd:bc:99:0a"), hostname: "sensor-ble", kind: .iot,
                  connectionType: .wifiMain, band: .band2G4, baseDown: 2_000, online: true, down: 0, up: 0),
        ]
    }

    public var capabilities: RouterCapabilities {
        var c = RouterCapabilities()
        c.routerInfo = true; c.deviceDiscovery = true; c.onlineOnlyList = true
        c.perDeviceTraffic = true; c.globalTraffic = true; c.wifiInfo = true; c.meshTopology = false
        return c
    }

    public func connect() async throws -> RouterInfo {
        state.withLock { $0.connected = true }
        return RouterInfo(host: "mock.local", vendor: "Mock",
                          model: "Mock AX3000", hardwareVersion: "V1",
                          firmwareVersion: "1.0.0-mock")
    }

    public func disconnect() async {
        state.withLock { $0.connected = false }
    }

    public func fetchAllKnownDevices() async throws -> [NetworkDevice] {
        let snapshot = state.withLock { state -> [MockDevice] in
            advanceLocked(&state)
            return state.devices
        }
        var ip = 100
        return snapshot.map { d in
            ip += 1
            return NetworkDevice(
                mac: d.mac, ip: "192.168.1.\(ip)",
                hostname: d.hostname.isEmpty ? nil : d.hostname,
                connectionType: d.connectionType, wifiBand: d.band,
                parentMAC: nil,
                uploadSpeed: d.up, downloadSpeed: d.down,
                isCurrentHost: d.hostname == "MacBook-Pro",
                isMeshNode: false, isBlocked: false, isOnline: d.online)
        }
    }

    public func fetchOnlineDevices() async throws -> [NetworkDevice] {
        try await fetchAllKnownDevices().filter(\.isOnline)
    }

    public func fetchRouterStatus() async throws -> RouterStatus {
        let totals = state.withLock { state -> (Int64, Int64) in
            advanceLocked(&state)
            let down = state.devices.filter(\.online).reduce(Int64(0)) { $0 + $1.down }
            let up = state.devices.filter(\.online).reduce(Int64(0)) { $0 + $1.up }
            return (down, up)
        }
        var status = RouterStatus()
        status.wanConnected = true
        status.wanIP = "100.64.12.34"
        status.wanProto = "pppoe"
        status.uptimeSeconds = 1_234_567
        status.wanDownloadBps = totals.0 + 120_000
        status.wanUploadBps = totals.1 + 30_000
        status.wifi = WiFiInfo(
            radios: [
                .init(band: .band2G4, enabled: true, ssid: "Home-2G", channel: 6, bandwidth: "40MHz"),
                .init(band: .band5G, enabled: true, ssid: "Home-5G", channel: 44, bandwidth: "80MHz"),
            ],
            unifiedSSID: "Home")
        return status
    }

    /// 持锁调用：推进模拟世界（约每 3 秒一次）。
    private func advanceLocked(_ state: inout State) {
        guard state.connected else { return }
        var rng = SystemRandomNumberGenerator()
        state.tick += 1
        for i in state.devices.indices {
            // 约 1/40 概率切换在线状态，制造动态感
            if Int.random(in: 0..<40, using: &rng) == 0 {
                state.devices[i].online.toggle()
                state.devices[i].down = 0; state.devices[i].up = 0
                continue
            }
            guard state.devices[i].online else { continue }
            let wave = Double(Int.random(in: 40...160, using: &rng)) / 100.0
            state.devices[i].down = Int64(Double(state.devices[i].baseDown) * wave)
            state.devices[i].up = state.devices[i].down / Int64.random(in: 6...14, using: &rng)
        }
    }
}

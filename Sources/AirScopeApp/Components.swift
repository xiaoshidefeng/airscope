import SwiftUI
import AirScopeKit

// MARK: - 通用小组件

/// 速率格式化（B/s → 人读）。
enum Fmt {
    static func bps(_ bps: Int64?) -> String {
        guard let b = bps else { return "—" }
        if b >= 1_000_000 { return String(format: "%.1f MB/s", Double(b) / 1_000_000) }
        if b >= 1_000 { return String(format: "%.0f KB/s", Double(b) / 1_000) }
        return "\(b) B/s"
    }

    static func bytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }

    static func relative(_ date: Date?) -> String {
        guard let date else { return "从未" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: date, relativeTo: Date())
    }
}

/// 状态圆点。
struct StatusDot: View {
    let color: Color
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
    }
}

/// 设备图标（按设备类型/连接方式选 SF Symbol）。
struct DeviceIcon: View {
    let record: DeviceRegistry.Record

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(tint)
            .frame(width: 30)
    }

    private var symbol: String {
        switch record.kindOverride ?? guessKind {
        case .computer: "desktopcomputer"
        case .phone: "iphone"
        case .tablet: "ipad.landscape"
        case .television: "tv"
        case .gamingConsole: "gamecontroller"
        case .iot: "homenpodot"
        case .router: "airport.extreme"
        case .unknown: record.device.connectionType == .wired ? "cable.connector" : "antenna.radiowaves.left.and.right"
        }
    }

    private var tint: Color {
        guard record.device.isOnline else { return .secondary.opacity(0.6) }
        switch record.device.connectionType {
        case .wired: return .indigo
        case .wifiGuest: return .orange
        default: return .accentColor
        }
    }

    private var guessKind: DeviceKind {
        let host = (record.device.hostname ?? "").lowercased()
        let name = record.displayName.lowercased()
        let all = host + " " + name
        if all.contains("iphone") || all.contains("android") || all.contains("phone") { return .phone }
        if all.contains("ipad") || all.contains("tablet") { return .tablet }
        if all.contains("macbook") || all.contains("mac-mini") || all.contains("imac") || all.contains("desktop") || all.contains("pc") { return .computer }
        if all.contains("tv") { return .television }
        if all.contains("ps5") || all.contains("playstation") || all.contains("xbox") || all.contains("switch") || all.contains("console") { return .gamingConsole }
        if all.contains("plug") || all.contains("sensor") || all.contains("cam") || all.contains("bulb") || all.contains("hub") || all.contains("pi") { return .iot }
        if record.device.isCurrentHost { return .computer }
        return .unknown
    }
}

/// 卡片容器（原生系统工具风格：浅描边 + 系统背景 + 10pt 圆角）。
struct Card<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.secondary)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.quaternary, lineWidth: 1)
        )
    }
}

/// 大数字统计。
struct StatTile: View {
    let value: String
    let label: String
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// 上下行速率对。
struct SpeedPair: View {
    let down: Int64?
    let up: Int64?

    var body: some View {
        HStack(spacing: 12) {
            Label(Fmt.bps(down), systemImage: "arrow.down")
                .foregroundStyle(.blue)
            Label(Fmt.bps(up), systemImage: "arrow.up")
                .foregroundStyle(.green)
        }
        .font(.callout.monospacedDigit())
        .contentTransition(.numericText())
    }
}

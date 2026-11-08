import SwiftUI
import AppKit
import AirScopeKit

// MARK: - 设计常量（间距 / 圆角 / 语义色，全 App 统一）

enum Theme {
    static let pagePadding: CGFloat = 20
    static let cardPadding: CGFloat = 16
    static let gap: CGFloat = 14
    static let corner: CGFloat = 12

    /// 语义色：下行=蓝、上行=绿；在线/离线状态。
    static let down = Color.blue
    static let up = Color.green
    static let online = Color.green
    static let offline = Color.gray
}

// MARK: - 通用小组件

/// 速率格式化（B/s → 人读）。
enum Fmt {
    static func bps(_ bps: Int64?) -> String {
        guard let b = bps else { return "—" }
        return bpsText(b)
    }

    /// 图表轴标签等 Double 场景。
    static func bps(_ bps: Double) -> String {
        bpsText(Int64(bps.rounded()))
    }

    private static func bpsText(_ b: Int64) -> String {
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

/// 剪贴板（设备详情复制 IP/MAC 用）。
enum Pasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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

    var symbol: String {
        switch record.kindOverride ?? guessKind {
        case .computer: "desktopcomputer"
        case .phone: "iphone"
        case .tablet: "ipad.landscape"
        case .television: "tv"
        case .gamingConsole: "gamecontroller"
        case .iot: "cpu"
        case .router: "airport.extreme"
        case .unknown: record.device.connectionType == .wired ? "cable.connector" : "antenna.radiowaves.left.and.right"
        }
    }

    var tint: Color {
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

/// 卡片容器：统一圆角/描边/内边距；可选图标与右上角"动线出口"（查看全部等）。
struct Card<Content: View, Trailing: View>: View {
    let title: String
    var icon: String?
    var trailing: Trailing
    var content: Content

    init(title: String, icon: String? = nil,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() },
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                trailing
            }
            content
        }
        .padding(Theme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.corner))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.corner)
                .strokeBorder(.quaternary, lineWidth: 1)
        )
    }
}

/// 胶囊小标签（IP / 频段 / 连接方式等元数据）。
struct Chip: View {
    let text: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage).font(.caption2) }
            Text(text)
                .font(.caption2)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(.quaternary, in: Capsule())
        .foregroundStyle(.secondary)
    }
}

/// 卡片右上角"查看全部"动线出口。
struct MoreLink: View {
    @Environment(AppModel.self) private var model
    let page: AppPage
    var text: String = "查看全部"

    var body: some View {
        Button {
            model.show(page)
        } label: {
            HStack(spacing: 2) {
                Text(text)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
            }
            .font(.caption.weight(.medium))
        }
        .buttonStyle(.link)
    }
}

/// 整行可点击的设备入口（下钻动线：概览/流量/Wi-Fi 列表共用）。
struct ClickableRow<Label: View>: View {
    @Environment(AppModel.self) private var model
    let mac: String
    let label: () -> Label

    @State private var hovering = false

    init(mac: String, @ViewBuilder label: @escaping () -> Label) {
        self.mac = mac
        self.label = label
    }

    var body: some View {
        Button {
            model.openDevice(mac)
        } label: {
            HStack(spacing: 8) {
                label()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(hovering ? Color.secondary : Color.secondary.opacity(0.3))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(hovering ? Color.primary.opacity(0.05) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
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
                .monospacedDigit()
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
                .foregroundStyle(Theme.down)
            Label(Fmt.bps(up), systemImage: "arrow.up")
                .foregroundStyle(Theme.up)
        }
        .font(.callout.monospacedDigit())
        .contentTransition(.numericText())
    }
}

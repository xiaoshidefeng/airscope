import SwiftUI
import AppKit
import Charts
import AirScopeKit

// MARK: - 设计常量（间距 / 圆角 / 语义色 / 动效，全 App 统一）

enum Theme {
    static let pagePadding: CGFloat = 20
    static let cardPadding: CGFloat = 16
    static let gap: CGFloat = 14
    static let corner: CGFloat = 12
    static let cornerSmall: CGFloat = 8

    /// 语义色：下行=蓝、上行=绿；在线/离线状态；告警=橙。
    static let down = Color.blue
    static let up = Color.green
    static let online = Color.green
    static let offline = Color.gray
    static let warn = Color.orange

    /// 数值微更新（速率/计数）统一用这一档轻动画：跟手但不跳。
    static let motion = Animation.snappy(duration: 0.25)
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

    /// hero 大数字排版用：数值与单位分开（19.8 / MB/s）。
    static func bpsParts(_ bps: Int64?) -> (value: String, unit: String) {
        guard let b = bps else { return ("—", "") }
        if b >= 1_000_000 { return (String(format: "%.1f", Double(b) / 1_000_000), "MB/s") }
        if b >= 1_000 { return (String(format: "%.0f", Double(b) / 1_000), "KB/s") }
        return ("\(b)", "B/s")
    }

    static func bytes(_ bytes: Int64) -> String {
        // ByteCountFormatter 对 0 会输出 "Zero KB"，图表轴上很怪
        if bytes == 0 { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }

    static func relative(_ date: Date?) -> String {
        guard let date else { return "从未" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: date, relativeTo: Date())
    }

    /// 菜单栏极简速率（占宽最小，例如 `1.2M` / `340K`）。
    static func compactBps(_ b: Int64) -> String {
        if b >= 1_000_000 { return String(format: "%.1fM", Double(b) / 1_000_000) }
        if b >= 1_000 { return String(format: "%.0fK", Double(b) / 1_000) }
        return "\(b)B"
    }

    /// 剩余时长（DHCP 租约 / 门户认证有效期，如 `42 分钟` / `5 小时 20 分`）。
    static func remaining(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds).rounded())
        if s < 60 { return "\(s) 秒" }
        let mins = s / 60
        if mins < 60 { return "\(mins) 分钟" }
        let hours = mins / 60
        let remMins = mins % 60
        if hours < 48 {
            return remMins > 0 ? "\(hours) 小时 \(remMins) 分" : "\(hours) 小时"
        }
        let days = hours / 24
        let remHours = hours % 24
        return remHours > 0 ? "\(days) 天 \(remHours) 小时" : "\(days) 天"
    }
}

/// 剪贴板（设备详情复制 IP/MAC 用）。
enum Pasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// 品牌 logo（SPM 资源里的 App 图标，打包脚本与侧栏/弹窗共用同一张）。
/// 注意：SwiftPM 不会编译 .xcassets（无 actool 时原样拷贝），所以用松散 PNG + 显式 URL 加载。
@MainActor
enum Brand {
    static let logo: NSImage? = {
        guard let url = Bundle.module.url(forResource: "logo", withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }()
}

/// 品牌圆角图标块：侧栏头部与菜单栏弹窗共用。加载失败回落到符号占位。
struct BrandMark: View {
    var size: CGFloat = 24

    var body: some View {
        if let img = Brand.logo {
            Image(nsImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
        } else {
            Image(systemName: "wifi")
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Color.accentColor,
                            in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
        }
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

/// 状态胶囊（在线/离线），详情页头部等显眼位置用。
struct StatusCapsule: View {
    let online: Bool

    var body: some View {
        HStack(spacing: 4) {
            StatusDot(color: online ? Theme.online : Theme.offline)
            Text(online ? "在线" : "离线")
                .font(.caption.weight(.medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background((online ? Theme.online : Theme.offline).opacity(0.14), in: Capsule())
        .foregroundStyle(online ? Theme.online : Color.secondary)
    }
}

/// 点击即复制的等宽值文本（IP/MAC），带 1 秒的对勾反馈。
struct CopyableText: View {
    let text: String
    var monospaced = true
    @State private var copied = false

    var body: some View {
        HStack(spacing: 5) {
            Text(text)
                .font(monospaced ? .callout.monospaced() : .callout)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.caption2)
                .foregroundStyle(copied ? Theme.online : Color.secondary.opacity(0.55))
        }
        .textSelection(.enabled)
        .contentShape(Rectangle())
        .onTapGesture {
            Pasteboard.copy(text)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
        }
        .help("点击复制")
        .animation(Theme.motion, value: copied)
    }
}

/// 设备类型 → 图标/颜色（唯一出处）。
struct DeviceIcon: View {
    let record: DeviceRegistry.Record
    var size: CGFloat = 17

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(tint)
    }

    var symbol: String {
        switch record.kindOverride ?? guessKind {
        case .unknown:
            // 未知类型回落到连接方式：有线=插头，无线=电波
            record.device.connectionType == .wired ? "cable.connector" : "antenna.radiowaves.left.and.right"
        case let kind:
            kind.symbol
        }
    }

    var tint: Color {
        guard record.device.isOnline else { return Theme.offline.opacity(0.55) }
        switch record.device.connectionType {
        case .wired: return .indigo
        case .wifiGuest: return Theme.warn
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

/// 着色图标块（参考 NetworkMonitor/stats 的设备行样式）：
/// 柔和底色衬出类型图标，是列表行的视觉锚点。
struct DeviceIconBlock: View {
    let record: DeviceRegistry.Record
    var size: CGFloat = 28

    var body: some View {
        let base = DeviceIcon(record: record)
        base
            .font(.system(size: size * 0.46, weight: .medium))
            .frame(width: size, height: size)
            .background(base.tint.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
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
        .background(.background.secondary,
                    in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.05), radius: 2.5, y: 1)
    }
}

/// 区块小标题（右侧可带补充说明），菜单栏面板与页面内分区共用。
struct SectionHeader: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if let detail {
                Text(detail)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// 占比条：track + 按比例填充，随数值平滑变化。
/// 设备排行 / 活跃设备行用（参考 NetworkMonitor 的 capsule bar）。
struct ShareBar: View {
    let fraction: Double  // 0…1，自动截断
    var tint: Color = Theme.down

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.07))
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    let clamped = min(max(fraction, 0), 1)
                    Capsule()
                        .fill(tint.gradient)
                        .frame(width: geo.size.width * clamped)
                        .animation(Theme.motion, value: clamped)
                }
            }
            .frame(height: 4)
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
    var icon: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(Theme.motion, value: value)
                if let icon {
                    Image(systemName: icon)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(tint.opacity(0.8))
                }
            }
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// 上下行速率对（紧凑行内版）。速率高频变化：原地刷新，不做数字过渡。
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
    }
}

/// hero 速率块：大数字 + 单位 + 色标图例（参考 stats Net 弹窗的 topValueView）。
struct HeroSpeed: View {
    let direction: Direction
    let bps: Int64?

    enum Direction { case down, up }

    private var tint: Color { direction == .down ? Theme.down : Theme.up }
    private var label: String { direction == .down ? "下行" : "上行" }
    private var arrow: String { direction == .down ? "arrow.down" : "arrow.up" }

    var body: some View {
        let parts = Fmt.bpsParts(bps)
        // 实时速率每轮轮询都变：数字直接原地刷新（对齐 stats 的做法），
        // 不做 numericText 过渡——大数字每 3 秒滑一次是持续的视觉噪音。
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(parts.value)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                Text(parts.unit)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                Image(systemName: arrow)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 设备类型映射（图标/中文名唯一出处）

extension DeviceKind {
    var symbol: String {
        switch self {
        case .computer: "desktopcomputer"
        case .phone: "iphone"
        case .tablet: "ipad.landscape"
        case .television: "tv"
        case .gamingConsole: "gamecontroller"
        case .iot: "cpu"
        case .router: "airport.extreme"
        case .unknown: "questionmark.square.dashed"
        }
    }

    var label: String {
        switch self {
        case .computer: "电脑"
        case .phone: "手机"
        case .tablet: "平板"
        case .television: "电视"
        case .gamingConsole: "游戏机"
        case .iot: "智能设备"
        case .router: "路由器"
        case .unknown: "未知"
        }
    }
}

// MARK: - 事件行 / 速率图（多处共用的复合组件）

/// 事件行：图标 + 「类型 · 名称」+ 时间。概览最近事件与设备详情相关事件共用；
/// 事件页用 showsDate 双行变体（含月日，List 行内自带 chevron）。
struct EventRow: View {
    let event: AppEvent
    var showsDate = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: event.icon)
                .foregroundStyle(Self.color(for: event.kind))
            if showsDate {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(event.kind.label) · \(event.deviceName)")
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(event.at.formatted(.dateTime.month().day().hour().minute().second()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("\(event.kind.label) · \(event.deviceName)")
                    .font(.callout)
                    .lineLimit(1)
                Spacer()
                Text(event.at.formatted(.dateTime.hour().minute().second()))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 事件语义色：恢复/上线=绿，网络切换=蓝，其余（离线/断网/需认证/异常）=橙。
    static func color(for kind: AppEvent.Kind) -> Color {
        switch kind {
        case .deviceOnline, .wanUp, .internetUp: Theme.online
        case .networkChanged: Theme.down
        default: .orange
        }
    }
}

/// Wi-Fi 信号强度 4 档条（基于 RSSI）。
struct SignalBarsView: View {
    let bars: Int
    var tint: Color {
        switch bars {
        case 4, 3: Theme.online
        case 2: Theme.warn
        default: .red
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(idx <= bars ? tint : Color.primary.opacity(0.14))
                    .frame(width: 3.5, height: CGFloat(4 + idx * 3))
            }
        }
        .frame(height: 16, alignment: .bottom)
    }
}

/// 公共/酒店网络安全体检单行：状态图标 + 标题 + 当前值 + 可选建议。
struct PublicCheckRow: View {
    let check: PublicNetworkCheck
    var compact: Bool = false

    private var icon: String {
        switch check.level {
        case .good: "checkmark.shield.fill"
        case .caution: "exclamationmark.shield.fill"
        case .warning: "lock.open.fill"
        case .info: "info.circle.fill"
        }
    }

    private var tint: Color {
        switch check.level {
        case .good: Theme.online
        case .caution: Theme.warn
        case .warning: .red
        case .info: .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(compact ? .caption : .callout)
                    .foregroundStyle(tint)
                    .frame(width: 16)
                Text(check.title)
                    .font(compact ? .caption.weight(.medium) : .callout.weight(.medium))
                Spacer(minLength: 8)
                Text(check.value)
                    .font(compact ? .caption : .callout)
                    .foregroundStyle(check.level == .warning ? .red : .secondary)
                    .lineLimit(1)
            }
            if !compact, let advice = check.advice {
                Text(advice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 24)
            }
        }
    }
}

/// 速率折线图：下行蓝（渐变面积）+ 上行绿（可选），Y 轴速率标签。
/// 概览趋势 / 流量页 WAN 趋势 / 设备详情历史 / 菜单栏迷你图共用。
struct SpeedChart: View {
    let points: [SpeedHistory.Point]
    var showsUp = true
    var showsArea = true
    var showsAxes = true

    var body: some View {
        Chart(points, id: \.at) { p in
            if showsArea {
                AreaMark(x: .value("时间", p.at), y: .value("下行", p.downBps))
                    .foregroundStyle(.linearGradient(
                        colors: [Theme.down.opacity(0.26), Theme.down.opacity(0.02)],
                        startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
            }
            LineMark(x: .value("时间", p.at), y: .value("下行", p.downBps))
                .foregroundStyle(Theme.down)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
                .interpolationMethod(.monotone)
            if showsUp {
                LineMark(x: .value("时间", p.at), y: .value("上行", p.upBps))
                    .foregroundStyle(Theme.up)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .interpolationMethod(.monotone)
            }
        }
        .chartXAxis {
            if showsAxes { AxisMarks() }
        }
        .chartYAxis {
            if showsAxes {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(Fmt.bps(v)).font(.caption2)
                        }
                    }
                }
            }
        }
        .chartLegend(.hidden)
    }
}

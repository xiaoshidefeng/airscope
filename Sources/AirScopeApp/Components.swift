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

    /// 菜单栏极简累计字节（`1.2G` / `340M` / `52K`，十进制，与 compactBps 同风格）。
    static func compactBytes(_ bytes: Int64) -> String {
        let b = max(0, bytes)
        if b >= 1_000_000_000 { return String(format: "%.1fG", Double(b) / 1_000_000_000) }
        if b >= 1_000_000 { return String(format: "%.0fM", Double(b) / 1_000_000) }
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

    /// 同步时刻：当天只显示时分秒；跨天带上日期。
    /// 断连几天后只显示「23:23:56」会被读成"刚刚才同步过"。
    static func syncStamp(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(.dateTime.hour().minute().second())
        }
        if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.month().day().hour().minute())
        }
        return date.formatted(.dateTime.year().month().day().hour().minute())
    }
}

/// 打开设置窗口（菜单栏弹窗 / 概览卡片 / 侧栏共用）。
/// LSUIElement 下直接调环境动作偶发"开了但在别的应用后面"：先激活 App，再兜底置前。
@MainActor
func openSettingsWindow(_ action: OpenSettingsAction) {
    NSApp.activate(ignoringOtherApps: true)
    action()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
        NSApp.activate(ignoringOtherApps: true)
        if let win = NSApp.windows.first(where: {
            $0.title == "设置"
                || $0.identifier?.rawValue.lowercased().contains("settings") == true
        }) {
            win.makeKeyAndOrderFront(nil)
        }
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

/// 菜单栏实时上下行指示：↓下行蓝 / ↑上行绿，速率 ≥1KB/s 的方向点亮，空闲置灰。
/// 数据断供（断连/过期）时整组隐藏（AppModel.showsMenuBarTrafficArrows 决定）。
struct MenuBarTrafficArrows: View {
    @Environment(AppModel.self) private var model

    private var downActive: Bool { (model.menuBarLiveTraffic?.down ?? 0) >= 1_000 }
    private var upActive: Bool { (model.menuBarLiveTraffic?.up ?? 0) >= 1_000 }

    var body: some View {
        HStack(spacing: 1) {
            Image(systemName: "arrow.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(downActive ? AnyShapeStyle(Theme.down) : AnyShapeStyle(.tertiary))
            Image(systemName: "arrow.up")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(upActive ? AnyShapeStyle(Theme.up) : AnyShapeStyle(.tertiary))
        }
        .animation(Theme.motion, value: downActive)
        .animation(Theme.motion, value: upActive)
        .accessibilityLabel("实时上下行")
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

/// 路由器连不上时的说明与修复入口（菜单栏弹窗紧凑版 / 概览卡片完整版共用）。
/// 说清「是什么问题、接下来会怎样、点哪里修」；用"已持续多久"代替"已重试 N 次"这种内部计数。
struct RouterIssueView: View {
    @Environment(AppModel.self) private var model

    let issue: ConnectionIssue
    /// true = 本机观测期间的路由器降级说明（此时不提供"改为仅观测本机"）。
    var isDegraded = false
    /// 菜单栏弹窗用：说明限 3 行、不展示技术细节。
    var compact = false
    /// 受管模式的头部/卡片标题已经显示了 issue.title 时关掉，避免同一句话连出两遍。
    var showsTitle = true
    var onOpenSettings: () -> Void
    var onUseLocalOnly: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsTitle {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.warn)
                    Text(issue.title)
                        .font(.caption.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
            Text(issue.explanation)
                .font(compact ? .caption : .callout)
                .foregroundStyle(showsTitle ? .secondary : .primary)
                .lineLimit(compact ? 3 : nil)
                .fixedSize(horizontal: false, vertical: true)
            if !compact, let detail = issue.technicalDetail, !issue.explanation.contains(detail) {
                Text(detail)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }

            // 重试是透明的：告诉用户后台还在试、下次什么时候试，而不是让人猜"是不是卡死了"
            // （管理地址非法时没有轮询循环在跑：既不会自动重试，"立即重试"也无事可做）
            if issue.kind != .invalidHost {
                HStack(spacing: 6) {
                    if let progress = progressLine {
                        Label(progress, systemImage: "clock")
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if model.isConnectingToRouter {
                        Text("正在重试…")
                            .foregroundStyle(Theme.warn)
                    } else if let wait = model.routerRetry.timeUntilAttempt(), wait > 0.5 {
                        Text("\(Fmt.remaining(wait))后自动重试")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }

            HStack(spacing: 8) {
                // 修复入口与"立即重试"谁是主按钮，取决于这个问题重试能不能自愈
                if issue.fix == .enterPassword {
                    fixButton(prominent: true)
                    if issue.kind != .invalidHost { retryButton(prominent: false) }
                } else if issue.kind == .invalidHost {
                    fixButton(prominent: true)
                } else {
                    retryButton(prominent: true)
                    fixButton(prominent: false)
                }
            }
            if !isDegraded, let onUseLocalOnly {
                Button(action: onUseLocalOnly) {
                    Label("改为仅观测本机", systemImage: "laptopcomputer")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .foregroundStyle(.secondary)
                .help("不再尝试连接路由器，只监控本机网卡；随时可在设置中改回")
            }
        }
        .padding(10)
        .background(Theme.warn.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// 重连中显示第几次；失败态（或已降级）显示已持续多久。刚失败几秒时不显示，避免噪音。
    private var progressLine: String? {
        let reconnecting: Int? = if case .reconnecting(let n) = model.connectionState { n } else { nil }
        if let since = model.routerRetry.failingSince {
            let age = Date().timeIntervalSince(since)
            if isDegraded || reconnecting == nil {
                return age >= 10 ? "已持续 \(Fmt.remaining(age))" : nil
            }
        }
        return reconnecting.map { "正在重连（第 \($0) 次）" }
    }

    private func retryButton(prominent: Bool) -> some View {
        Button {
            model.retryRouterNow()
        } label: {
            Label("立即重试", systemImage: "arrow.clockwise")
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity)
        }
        .controlSize(.small)
        .buttonStyle(prominent ? AnyPrimitiveButtonStyle(.borderedProminent) : AnyPrimitiveButtonStyle(.bordered))
        .disabled(model.isConnectingToRouter)
    }

    private func fixButton(prominent: Bool) -> some View {
        Button(action: onOpenSettings) {
            Label(issue.actionTitle, systemImage: issue.fix == .enterPassword ? "key" : "gearshape")
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .controlSize(.small)
        .buttonStyle(prominent ? AnyPrimitiveButtonStyle(.borderedProminent) : AnyPrimitiveButtonStyle(.bordered))
    }
}

/// 按主次切换按钮样式用（SwiftUI 的按钮样式是具体类型，三元表达式需要擦除）。
private struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {
    private let makeBody: (Configuration) -> AnyView

    init(_ style: some PrimitiveButtonStyle) {
        makeBody = { AnyView(style.makeBody(configuration: $0)) }
    }

    func makeBody(configuration: Configuration) -> some View {
        makeBody(configuration)
    }
}

/// 受管数据过期提示：断连后设备与速率都停在最后一次同步，明确标出时刻而不是冒充实时。
/// lastSync 为 nil（本次运行还没同步过）时直接不显示——没有旧数据需要交代。
struct StaleDataNote: View {
    let lastSync: Date?
    /// 菜单栏弹窗用的小号版。
    var compact = false

    var body: some View {
        if let lastSync {
            Label("数据停留在 \(Fmt.syncStamp(lastSync))，路由器断开期间未更新",
                  systemImage: "clock.arrow.circlepath")
                .font(compact ? .caption2 : .caption)
                .foregroundStyle(.tertiary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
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
        // 无数据（受管数据过期）时占位符用弱化色：语义色的大横线看起来像一条空进度条
        let valueTint: AnyShapeStyle = bps == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(tint)
        // 实时速率每轮轮询都变：数字直接原地刷新（对齐 stats 的做法），
        // 不做 numericText 过渡——大数字每 3 秒滑一次是持续的视觉噪音。
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(parts.value)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(valueTint)
                Text(parts.unit)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                Image(systemName: arrow)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(valueTint)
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

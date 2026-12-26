import SwiftUI
import AppKit

// MARK: - 扫描按钮

/// 统一的扫描 / 停止按钮：扫描中变成“停止”，并保留已扫到的结果
struct ScanButton: View {
    var scanning: Bool
    var title: String = L("重新扫描")
    var primary: Bool = false
    let start: () -> Void
    let stop: () -> Void

    var body: some View {
        if scanning {
            Button { stop() } label: {
                Label(L("停止"), systemImage: "stop.fill")
            }
            .buttonStyle(GhostButtonStyle(compact: !primary))
            .help(L("停止扫描，保留已经扫到的结果"))
        } else if primary {
            Button(action: start) {
                Label(title, systemImage: "arrow.clockwise")
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut("r", modifiers: .command)
            .help(L("重新扫描（⌘R）"))
        } else {
            Button(action: start) {
                Label(title, systemImage: "arrow.clockwise")
            }
            .buttonStyle(GhostButtonStyle(compact: true))
            .keyboardShortcut("r", modifiers: .command)
            .help(L("重新扫描（⌘R）"))
        }
    }
}

// MARK: - 横幅

/// 权限等全局状态提示条
struct Banner: View {
    enum Tone {
        case info
        case warning
        case danger

        var color: Color {
            switch self {
            case .info: return Theme.secondary
            case .warning: return Theme.warn
            case .danger: return Theme.danger
            }
        }
    }

    var symbol: String
    var title: String
    var detail: String?
    var tone: Tone = .warning
    var actionTitle: String?
    var action: (() -> Void)?
    var onDismiss: (() -> Void)?

    @ObservedObject private var display = DisplayOptions.shared

    private var reduceTransparency: Bool { display.reduceTransparency }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tone.color)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(GhostButtonStyle(compact: true))
            }
            if let onDismiss {
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textFaint)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("关闭提示"))
                .accessibilityLabel(L("关闭提示"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.ultraThinMaterial)
                .opacity(reduceTransparency ? 0 : 1)
        )
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.controlFill(0.55))
        )
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(tone.color.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(tone.color.opacity(0.30), lineWidth: 1)
        )
    }
}

// MARK: - 失败详情

/// 清理失败项的完整原因，替代一闪而过的提示
struct FailureSheet: View {
    let report: CleanReport
    @Environment(\.dismiss) private var dismiss
    /// 以浮层方式展示时由宿主关闭；直接作为 sheet 使用时走 dismiss
    var onClose: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                IconBadge(symbol: "exclamationmark.triangle.fill", gradient: Theme.warmGradient, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("{0} 项没有删除成功", [String(describing: (report.failures.count))]))
                        .font(.display(16, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(L("文件可能受系统保护、正在被占用，或需要额外授权"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textFaint)
                }
                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 14)

            Divider().overlay(Theme.stroke)

            ScrollView {
                VStack(spacing: 1) {
                    ForEach(Array(report.failures.enumerated()), id: \.offset) { _, failure in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "doc")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textFaint)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text((failure.path as NSString).lastPathComponent)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Text(failure.path)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textFaint)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if !failure.reason.isEmpty {
                                    Text(failure.reason)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.warn)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                            Button(L("显示")) {
                                NSWorkspace.shared.activateFileViewerSelecting([
                                    URL(fileURLWithPath: failure.path)
                                ])
                            }
                            .buttonStyle(GhostButtonStyle(compact: true))
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 9)
                    }
                }
                .padding(.vertical, 6)
            }

            Divider().overlay(Theme.stroke)

            HStack {
                Text(L("被占用的文件退出相关应用后可以重试"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
                Spacer()
                Button(L("知道了")) {
                    if let onClose {
                        onClose()
                    } else {
                        dismiss()
                    }
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(width: 560, height: 420)
        .background(Theme.background)
    }
}

// MARK: - 卡片

struct CardBackground: ViewModifier {
    var padding: CGFloat = 18
    var radius: CGFloat = 18
    var highlighted: Bool = false

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                // 玻璃质感：上亮下暗的渐变填充，替代原先的纯平铺半透明色
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Theme.glassFill(strength: highlighted ? 1.45 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        Theme.glassBorder(highlighted ? Theme.accent : nil),
                        lineWidth: 1
                    )
            )
            .shadow(color: Theme.cardShadow(highlighted),
                    radius: highlighted ? 22 : 12,
                    y: highlighted ? 10 : 5)
            .shadow(color: highlighted ? Theme.accent.opacity(0.18) : .clear,
                    radius: 36, y: 0)
    }
}

extension View {
    func card(padding: CGFloat = 18, radius: CGFloat = 18, highlighted: Bool = false) -> some View {
        modifier(CardBackground(padding: padding, radius: radius, highlighted: highlighted))
    }
}

// MARK: - 按钮

struct PrimaryButtonStyle: ButtonStyle {
    var tint: LinearGradient = Theme.accentGradient
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 12 : 20)
            .padding(.vertical, compact ? 6 : 10)
            .background(
                Capsule()
                    .fill(tint)
                    .overlay(
                        Capsule().fill(
                            LinearGradient(colors: [.white.opacity(0.28), .clear],
                                           startPoint: .top, endPoint: .bottom)
                        )
                    )
            )
            .shadow(color: Color(hex: 0xB33BFF).opacity(configuration.isPressed ? 0.15 : 0.45),
                    radius: configuration.isPressed ? 5 : 14, y: 4)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct GhostButtonStyle: ButtonStyle {
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12.5 : 13.5, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, compact ? 12 : 18)
            .padding(.vertical, compact ? 6 : 10)
            .background(
                Capsule().fill(
                    LinearGradient(
                        colors: [Theme.controlFill(configuration.isPressed ? 0.72 : 1),
                                 Theme.controlFill(configuration.isPressed ? 0.56 : 0.68)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
            )
            .overlay(
                Capsule().strokeBorder(Theme.glassBorder(), lineWidth: 1)
            )
            .shadow(color: Theme.cardShadow(false), radius: 6, y: 2)
    }
}

/// 破坏性操作样式：与主强调渐变区分开，用危险色描边和文字提示不可恢复
struct DangerButtonStyle: ButtonStyle {
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
            .foregroundStyle(Theme.danger)
            .padding(.horizontal, compact ? 12 : 18)
            .padding(.vertical, compact ? 6 : 10)
            .background(
                Capsule().fill(Theme.danger.opacity(configuration.isPressed ? 0.26 : 0.14))
            )
            .overlay(
                Capsule().strokeBorder(Theme.danger.opacity(configuration.isPressed ? 0.75 : 0.45), lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

// MARK: - 环形进度

struct RingGauge: View {
    var progress: Double          // 0...1
    var lineWidth: CGFloat = 12
    var gradient: LinearGradient = Theme.accentGradient
    var track: Color = Theme.surface(0.08)
    var label: String = L("进度")

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let trimmed = Circle().trim(from: 0, to: max(0.001, min(1, progress)))
        ZStack {
            Circle().stroke(track, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            // 光晕层：让彩色弧线带一点霓虹外发光
            trimmed
                .stroke(gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .blur(radius: lineWidth * 0.55)
                .opacity(0.55)
            trimmed
                .stroke(gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(Motion.easeOut(0.45, reduceMotion: reduceMotion), value: progress)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text("\(Int(min(1, max(0, progress)) * 100))%"))
    }
}

// MARK: - 细条

struct MeterBar: View {
    var value: Double   // 0...1
    var gradient: LinearGradient = Theme.accentGradient
    var height: CGFloat = 6
    var label: String = L("进度")

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.surface(0.08))
                Capsule()
                    .fill(gradient)
                    .frame(width: max(2, geo.size.width * min(1, max(0, value))))
                    .shadow(color: Theme.accent.opacity(0.45), radius: height * 0.8, y: 0)
                    .animation(Motion.easeOut(0.3, reduceMotion: reduceMotion), value: value)
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text("\(Int(min(1, max(0, value)) * 100))%"))
    }
}

// MARK: - 图标胶囊

struct IconBadge: View {
    var symbol: String
    var gradient: LinearGradient = Theme.accentGradient
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            // 实色渐变磁贴：比原先的淡色描边方块更有辨识度
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(gradient)
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(
                    LinearGradient(colors: [Color.white.opacity(0.38), .clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8)
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(Color.white)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.30), radius: size * 0.18, y: size * 0.10)
    }
}

// MARK: - 小标签

struct Tag: View {
    var text: String
    var color: Color = Theme.textDim

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.16)))
            .overlay(Capsule().strokeBorder(color.opacity(0.28), lineWidth: 0.8))
    }
}

/// 流式标签布局：一行放不下时自动换行，避免标签内部折行或溢出
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            totalWidth = max(totalWidth, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        let height = subviews.isEmpty ? 0 : y + rowHeight
        return CGSize(width: maxWidth.isFinite ? maxWidth : totalWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.minX + maxWidth {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - 区块标题

struct SectionTitle: View {
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.display(17, weight: .semibold))
                .foregroundStyle(Theme.text)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textFaint)
            }
        }
    }
}

// MARK: - 空状态

struct EmptyHint: View {
    var symbol: String
    var title: String
    var detail: String

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.10))
                    .frame(width: 76, height: 76)
                Circle()
                    .strokeBorder(Theme.accent.opacity(0.22), lineWidth: 1)
                    .frame(width: 76, height: 76)
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.accent)
                    .shadow(color: Theme.accent.opacity(0.4), radius: 8)
            }
            Text(title)
                .font(.display(16, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text(detail)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textFaint)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }
}

// MARK: - 迷你折线

struct Sparkline: View {
    var values: [Double]   // 0...1
    var gradient: LinearGradient = Theme.accentGradient

    var body: some View {
        GeometryReader { geo in
            let pts = points(in: geo.size)
            ZStack {
                if pts.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: pts[0].x, y: geo.size.height))
                        pts.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: geo.size.height))
                        path.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [Theme.accent.opacity(0.25), .clear],
                                         startPoint: .top, endPoint: .bottom))

                    Path { path in
                        path.move(to: pts[0])
                        pts.dropFirst().forEach { path.addLine(to: $0) }
                    }
                    .stroke(gradient, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let step = size.width / CGFloat(values.count - 1)
        return values.enumerated().map { idx, value in
            CGPoint(x: CGFloat(idx) * step,
                    y: size.height * (1 - CGFloat(min(1, max(0, value)))))
        }
    }
}

// MARK: - 分段环形图

/// 分段圆环：用于磁盘占用等多段占比展示，每段独立渐变并带外发光
struct SegmentedRing: View {
    struct Segment: Identifiable {
        var id = UUID()
        var value: Double
        var gradient: LinearGradient
        var color: Color
        var label: String
    }

    var segments: [Segment]
    var lineWidth: CGFloat = 16
    var gap: Double = 0.006

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var arcs: [(segment: Segment, from: Double, to: Double)] {
        let total = max(segments.reduce(0) { $0 + $1.value }, 0.0001)
        var cursor = 0.0
        return segments.map { segment in
            let from = cursor
            cursor += max(0, segment.value) / total
            return (segment, from, cursor)
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.surface(0.07), style: StrokeStyle(lineWidth: lineWidth))
            ForEach(arcs, id: \.segment.id) { arc in
                let span = arc.to - arc.from
                let inset = min(gap, span / 3)
                Circle()
                    .trim(from: arc.from + inset, to: arc.to - inset)
                    .stroke(arc.segment.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: arc.segment.color.opacity(0.55), radius: lineWidth * 0.5)
                    .animation(Motion.easeOut(0.5, reduceMotion: reduceMotion), value: arc.segment.value)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(segments.map { $0.label }.joined(separator: L("、"))))
        .accessibilityValue(Text(
            segments.map { "\($0.label) \(Int(min(1, max(0, $0.value)) * 100))%" }
                .joined(separator: L("，"))
        ))
    }
}

// MARK: - 彩色磁贴

/// 彩色 Bento 磁贴底：饱和渐变 + 左上高光 + 细亮边
struct BentoTileBackground: View {
    var colors: [Color]
    var radius: CGFloat = 24

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(
                LinearGradient(colors: colors,
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .overlay(
                // 高光放在右上角图标区，避免冲淡左上角标签的白字对比度
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(
                        RadialGradient(colors: [Color.white.opacity(0.18), .clear],
                                       center: .topTrailing, startRadius: 6, endRadius: 320)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.40), .white.opacity(0.06)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .shadow(color: colors[1].opacity(0.45), radius: 22, y: 12)
            .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
    }
}

/// 磁贴里的大号光泽图标：圆角团块 + 高光反射 + 白色符号，近似参考里的 3D 玻璃质感
struct TileArtwork: View {
    var symbol: String
    var colors: [Color]
    var size: CGFloat = 128
    var rotation: Double = -8

    var body: some View {
        ZStack {
            // 外发光
            RoundedRectangle(cornerRadius: size * 0.36, style: .continuous)
                .fill(colors[0])
                .blur(radius: size * 0.24)
                .opacity(0.55)

            // 主体
            RoundedRectangle(cornerRadius: size * 0.36, style: .continuous)
                .fill(
                    LinearGradient(colors: [colors[0], colors[1]],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.36, style: .continuous)
                        .fill(
                            RadialGradient(colors: [Color.white.opacity(0.42), .clear],
                                           center: .topLeading,
                                           startRadius: 2, endRadius: size * 0.62)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.36, style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [.white.opacity(0.70), .white.opacity(0.04)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: size * 0.014
                        )
                )

            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.30), radius: size * 0.08, y: size * 0.045)
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(rotation))
        .shadow(color: colors[1].opacity(0.65), radius: size * 0.22, y: size * 0.10)
    }
}

/// 底部悬浮的圆形主动作按钮（扫描 / 停止 / 清理 / 运行）
struct ActionOrb: View {
    var title: String
    var busy: Bool = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false
    @State private var spinning = false
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if !reduceMotion {
                    Circle()
                        .stroke(Color.white.opacity(0.32), lineWidth: 2)
                        .frame(width: 104, height: 104)
                        .scaleEffect(pulsing ? 1.14 : 0.92)
                        .opacity(pulsing ? 0 : 0.85)
                }
                // 忙碌态：外圈旋转进度弧
                if busy {
                    Circle()
                        .trim(from: 0, to: 0.28)
                        .stroke(Color.white.opacity(0.88),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .frame(width: 92, height: 92)
                        .rotationEffect(.degrees(spinning ? 360 : 0))
                        .onAppear {
                            guard !reduceMotion else { return }
                            withAnimation(.linear(duration: 1.0).repeatForever(autoreverses: false)) {
                                spinning = true
                            }
                        }
                }
                Circle()
                    .fill(
                        // 深洋红 → 紫罗兰：白字对比度 ≥4.9:1，亮洋红留给外发光
                        LinearGradient(colors: [Color(hex: 0xB02FD8), Color(hex: 0x6F4BFF)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .overlay(
                        Circle().fill(
                            RadialGradient(colors: [Color.white.opacity(0.50), .clear],
                                           center: .topLeading, startRadius: 2, endRadius: 46)
                        )
                    )
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.88), lineWidth: 2.5))
                    .frame(width: 76, height: 76)
                    .shadow(color: Color(hex: 0xB33BFF).opacity(0.85), radius: hovering ? 26 : 20, y: 5)
                Text(title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            }
            .frame(width: 108, height: 108)
            .scaleEffect(hovering ? 1.05 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.16), value: hovering)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.9).repeatForever(autoreverses: false)) {
                pulsing = true
            }
        }
        .accessibilityLabel(Text(title))
    }
}

/// 通用彩色功能磁贴：标签 + 大数值 + 说明 + 右上角出血光泽图标
struct BentoFeatureTile: View {
    var label: String
    var value: String
    var caption: String
    var symbol: String
    var colors: [Color]
    var artworkSize: CGFloat = 124
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topLeading) {
                TileArtwork(symbol: symbol, colors: colors, size: artworkSize, rotation: -10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .offset(x: artworkSize * 0.22, y: -artworkSize * 0.15)

                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(label)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.96))
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(hovering ? 0.95 : 0.6))
                    }
                    Spacer(minLength: 4)
                    Text(value)
                        .font(.display(27, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .contentTransition(.numericText())
                        .animation(Motion.easeOut(0.35, reduceMotion: reduceMotion), value: value)
                    Text(caption)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .padding(.top, 3)
                }
                .padding(16)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .background(BentoTileBackground(colors: colors, radius: 24))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(hovering ? 0.40 : 0), lineWidth: 1.5)
            )
            .scaleEffect(hovering ? 1.012 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.16), value: hovering)
        .accessibilityLabel(Text(L("{0}，{1}，{2}", [String(describing: (label)), String(describing: (value)), String(describing: (caption))])))
    }
}

// MARK: - 扫描光球

/// 扫描中的主视觉：旋转光扫 + 进度环 + 玻璃中心；智能扫描与清理页共用
struct ScanOrb: View {
    var progress: Double
    var phase: String
    var detail: String
    var size: CGFloat = 176

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        VStack(spacing: 24) {
            ZStack {
                // 底部光晕
                Circle()
                    .fill(RadialGradient(colors: [Theme.accent.opacity(0.22), .clear],
                                         center: .center,
                                         startRadius: size * 0.10,
                                         endRadius: size * 0.72))
                    .frame(width: size * 1.55, height: size * 1.55)

                // 轨道底环
                Circle()
                    .stroke(Theme.surface(0.08), lineWidth: 8)
                    .frame(width: size, height: size)

                // 旋转扫光
                Circle()
                    .trim(from: 0, to: 0.34)
                    .stroke(
                        AngularGradient(
                            colors: [Theme.accent.opacity(0), Theme.accent, Color(hex: 0x4FB4FF)],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 8, lineCap: .round)
                    )
                    .frame(width: size, height: size)
                    .rotationEffect(.degrees(spinning ? 360 : 18))
                    .blur(radius: 0.4)

                // 实际进度细环
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, progress)))
                    .stroke(Theme.surface(0.22), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: size - 28, height: size - 28)
                    .animation(Motion.easeOut(0.3, reduceMotion: reduceMotion), value: progress)

                // 玻璃内圆
                Circle()
                    .fill(Theme.surface(0.05))
                    .frame(width: size - 50, height: size - 50)
                    .overlay(
                        Circle().strokeBorder(Theme.glassBorder(), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.25), radius: 14, y: 6)

                VStack(spacing: 2) {
                    Text("\(Int(min(1, max(0, progress)) * 100))%")
                        .font(.numeric(size * 0.19, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .contentTransition(.numericText())
                    Text(L("扫描中"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .frame(width: size, height: size)

            VStack(spacing: 6) {
                Text(phase.isEmpty ? L("正在准备…") : phase)
                    .font(.display(16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textFaint)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 2.4).repeatForever(autoreverses: false)) {
                spinning = true
            }
        }
    }
}

// MARK: - 清理前确认

/// 统一的清理前确认请求：标题、说明与确认后执行的动作
struct CleanConfirmRequest: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var confirmTitle: String = L("清理")
    let action: () -> Void
}

extension View {
    /// 按 `Preferences.confirmBeforeClean` 统一弹出清理前确认
    func cleanConfirm(_ request: Binding<CleanConfirmRequest?>) -> some View {
        alert(item: request) { req in
            Alert(
                title: Text(req.title),
                message: Text(req.message),
                primaryButton: .destructive(Text(req.confirmTitle)) { req.action() },
                secondaryButton: .cancel(Text(L("取消")))
            )
        }
    }
}

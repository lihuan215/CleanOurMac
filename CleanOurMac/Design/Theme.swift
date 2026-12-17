import SwiftUI
import AppKit

/// 全局视觉基调：深紫玻璃底 + 洋红霓虹高光，彩色 Bento 磁贴
enum Theme {
    static let background = adaptive(NSColor(hexValue: 0xF6F2FC), NSColor(hexValue: 0x1E0A38))
    static let backgroundLift = adaptive(NSColor(hexValue: 0xFFFFFF), NSColor(hexValue: 0x2A0F4D))
    static let card = surface(0.05)
    static let cardStrong = surface(0.09)
    static let stroke = surface(0.10)
    static let strokeStrong = surface(0.18)

    /// 主强调色：绿色，用于完成态、勾选与正向数值（对齐参考里的绿色 ✓）
    static let accent = adaptive(NSColor(hexValue: 0x0FA36B), NSColor(hexValue: 0x4BE39A))
    static let accentDeep = adaptive(NSColor(hexValue: 0x0A7F55), NSColor(hexValue: 0x25C286))
    /// 品牌渐变：洋红 → 紫罗兰，用于主按钮、圆形势能按钮与选中态
    static let accentGradient = LinearGradient(
        colors: [Color(light: 0xA62BD6, dark: 0xF25CFF),
                 Color(light: 0x5B4BE8, dark: 0x8B6BFF)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    static let secondary = adaptive(NSColor(hexValue: 0x0F86C4), NSColor(hexValue: 0x57D6FF))
    static let warn = adaptive(NSColor(hexValue: 0xC77800), NSColor(hexValue: 0xFFB84D))
    static let danger = adaptive(NSColor(hexValue: 0xD64545), NSColor(hexValue: 0xFF6B6B))
    static let text = adaptive(NSColor(hexValue: 0x180F26), NSColor(white: 1, alpha: 0.96))
    static let textDim = adaptive(NSColor(hexValue: 0x5A4E70), NSColor(white: 1, alpha: 0.72))
    static let textFaint = adaptive(NSColor(hexValue: 0x7D7292), NSColor(white: 1, alpha: 0.52))
    /// 侧栏未选中图标：浅色下用较深的紫灰保证清晰
    static let navIcon = adaptive(NSColor(hexValue: 0x4A4060), NSColor(white: 1, alpha: 0.62))

    /// 低透明度表面：深色用白、浅色用黑
    static func surface(_ alpha: Double) -> Color {
        adaptive(NSColor(white: 0, alpha: alpha), NSColor(white: 1, alpha: alpha))
    }

    static let warmGradient = LinearGradient(
        colors: [warn, danger],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )

    /// 安全项用品牌洋红，注意项用暖橙红
    static func gradient(forRisk risk: Risk) -> LinearGradient {
        risk == .safe ? accentGradient : warmGradient
    }

    /// 清理规则分组配色：让不同类别的行图标有颜色区分
    static func groupGradient(_ group: String) -> LinearGradient {
        let colors: [Color]
        switch group {
        case "系统垃圾": colors = TilePalette.green
        case "应用缓存": colors = TilePalette.blue
        case "开发垃圾": colors = TilePalette.violet
        case "浏览器": colors = TilePalette.teal
        case "废纸篓": colors = TilePalette.orange
        default: colors = [Color(hex: 0x5B4BE8), Color(hex: 0x2E1F8F)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 玻璃卡片填充：深色为白色半透明玻璃，浅色为干净的白色卡片
    static func glassFill(strength: Double = 1) -> LinearGradient {
        LinearGradient(
            colors: [adaptive(NSColor(white: 1, alpha: 0.96),
                              NSColor(white: 1, alpha: 0.085 * strength)),
                     adaptive(NSColor(white: 1, alpha: 0.80),
                              NSColor(white: 1, alpha: 0.028 * strength))],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    /// 玻璃卡片描边：深色为白色高光边，浅色为淡紫描边；传入 tint 时带模块主色
    static func glassBorder(_ tint: Color? = nil) -> LinearGradient {
        let top = tint?.opacity(0.55)
            ?? adaptive(NSColor(hexValue: 0xDCD3F0), NSColor(white: 1, alpha: 0.18))
        let bottom = adaptive(NSColor(hexValue: 0xEDE7F8), NSColor(white: 1, alpha: 0.035))
        return LinearGradient(colors: [top, bottom],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 卡片投影：浅色用淡紫柔光，深色用黑色阴影
    static func cardShadow(_ strong: Bool) -> Color {
        adaptive(NSColor(srgbRed: 0.36, green: 0.22, blue: 0.56, alpha: strong ? 0.20 : 0.12),
                 NSColor(white: 0, alpha: strong ? 0.34 : 0.20))
    }

    /// 控件表面：浅色为白色哑光，深色为白色半透明玻璃
    static func controlFill(_ strength: Double = 1) -> Color {
        adaptive(NSColor(white: 1, alpha: 0.94 * strength),
                 NSColor(white: 1, alpha: 0.10 * strength))
    }

    /// 为块状图/图标提供一组柔和点缀色
    static let palette: [Color] = [
        adaptive(NSColor(hexValue: 0x0B9C87), NSColor(hexValue: 0x3DF0C4)),
        adaptive(NSColor(hexValue: 0x2D7FD4), NSColor(hexValue: 0x4FB4FF)),
        adaptive(NSColor(hexValue: 0x6B5BD6), NSColor(hexValue: 0x8E7BFF)),
        adaptive(NSColor(hexValue: 0xC77800), NSColor(hexValue: 0xFFB84D)),
        adaptive(NSColor(hexValue: 0xD8477A), NSColor(hexValue: 0xFF7A9C)),
        adaptive(NSColor(hexValue: 0x2E9A6E), NSColor(hexValue: 0x5AD1A0)),
        adaptive(NSColor(hexValue: 0x3B7BD6), NSColor(hexValue: 0x69A6FF)),
        adaptive(NSColor(hexValue: 0x8B5BD6), NSColor(hexValue: 0xC08BFF))
    ]

    static func color(forIndex index: Int) -> Color {
        palette[abs(index) % palette.count]
    }

    // MARK: - 动态颜色

    /// 在浅色/深色外观下分别返回不同的颜色
    static func adaptive(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark : light
        })
    }
}

/// 彩色 Bento 磁贴的配色（亮 → 深），磁贴自带饱和渐变与白字，不随明暗模式变化
enum TilePalette {
    static let green = [Color(hex: 0x52DF8A), Color(hex: 0x0A6A50)]
    static let magenta = [Color(hex: 0xFF5FBB), Color(hex: 0x5C1394)]
    static let orange = [Color(hex: 0xFFA84E), Color(hex: 0xA6320A)]
    static let blue = [Color(hex: 0x4C8DFF), Color(hex: 0x1A2AA8)]
    static let teal = [Color(hex: 0x3ADFD0), Color(hex: 0x075071)]
    static let violet = [Color(hex: 0xB95CFF), Color(hex: 0x3E16B0)]
}

/// 每个模块的主色：侧栏图标、模块徽标与强调元素共用，便于一眼区分
extension Module {
    var tint: Color {
        switch self {
        case .dashboard: return Color(light: 0x0B9C87, dark: 0x3DF0C4)
        case .smartCare: return Color(light: 0x8B2BD6, dark: 0xF25CFF)
        case .cleanup: return Color(light: 0x0E86C4, dark: 0x36C6FF)
        case .largeFiles: return Color(light: 0xC96A00, dark: 0xFFB13D)
        case .duplicates: return Color(light: 0x2C6FD8, dark: 0x5AA8FF)
        case .similarImages: return Color(light: 0xC93A78, dark: 0xFF6FA8)
        case .privacy: return Color(light: 0x1F8F4E, dark: 0x45D483)
        case .mailAttachments: return Color(light: 0x0F8AA8, dark: 0x35C7E8)
        case .uninstaller: return Color(light: 0xC93E3E, dark: 0xFF6B6B)
        case .updater: return Color(light: 0x4A4FC9, dark: 0x7B82FF)
        case .loginItems: return Color(light: 0xB57A00, dark: 0xFFC247)
        case .extensions: return Color(light: 0x7A45C9, dark: 0xB07CFF)
        case .spaceLens: return Color(light: 0x0D8F9C, dark: 0x2FD9E8)
        case .optimize: return Color(light: 0xB88A00, dark: 0xFFD23D)
        case .status: return Color(light: 0xC2385A, dark: 0xFF5F8A)
        case .activity: return Color(light: 0x5A6B80, dark: 0x9AB0C9)
        }
    }

    var tintGradient: LinearGradient {
        LinearGradient(colors: [tint, tint.opacity(0.62)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension NSColor {
    convenience init(hexValue: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hexValue >> 16) & 0xFF) / 255,
            green: CGFloat((hexValue >> 8) & 0xFF) / 255,
            blue: CGFloat(hexValue & 0xFF) / 255,
            alpha: alpha
        )
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }

    /// 自适应颜色：浅色模式用 light，深色模式用 dark
    init(light: UInt32, dark: UInt32) {
        self = Theme.adaptive(NSColor(hexValue: light), NSColor(hexValue: dark))
    }
}

/// 动画降级：系统开启「减弱动态效果」后返回 nil，表示不做过渡动画
enum Motion {
    static func easeInOut(_ duration: Double, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: duration)
    }

    static func easeOut(_ duration: Double, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: duration)
    }
}

extension Font {
    /// 标题字体：SF Pro（贴近 macOS 原生观感）
    static func display(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight)
    }

    static func numeric(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

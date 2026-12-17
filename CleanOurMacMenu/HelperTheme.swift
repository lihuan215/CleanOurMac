import SwiftUI

/// 独立菜单栏面板的深紫玻璃视觉基调
enum HelperTheme {
    static let backgroundTop = Color(red: 0.21, green: 0.05, blue: 0.35)
    static let backgroundMid = Color(red: 0.11, green: 0.03, blue: 0.21)
    static let backgroundBottom = Color(red: 0.06, green: 0.015, blue: 0.12)

    static let accent = Color(red: 0.95, green: 0.36, blue: 1.0)
    static let accent2 = Color(red: 0.55, green: 0.42, blue: 1.0)
    static let green = Color(red: 0.29, green: 0.89, blue: 0.60)
    static let blue = Color(red: 0.34, green: 0.72, blue: 1.0)
    static let orange = Color(red: 1.0, green: 0.72, blue: 0.30)
    static let red = Color(red: 1.0, green: 0.42, blue: 0.42)

    static let text = Color.white.opacity(0.96)
    static let textDim = Color.white.opacity(0.72)
    static let textFaint = Color.white.opacity(0.48)
    static let stroke = Color.white.opacity(0.10)
    static let card = Color.white.opacity(0.065)
    static let cardStrong = Color.white.opacity(0.10)
    static let progressTrack = Color.white.opacity(0.12)

    static let accentGradient = LinearGradient(
        colors: [accent, accent2],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let background = LinearGradient(
        colors: [backgroundTop, backgroundMid, backgroundBottom],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static func gradient(_ colors: [Color]) -> LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

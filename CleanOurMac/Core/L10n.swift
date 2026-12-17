import Foundation

/// 文案本地化：以简体中文原文为 key，英文译文放在 en.lproj/Localizable.strings。
/// 不使用 SwiftUI 的 LocalizedStringKey 自动查找，是因为模型层、错误提示与通知文案
/// 都是普通 String，需要统一的本地化入口，避免同一句话在不同路径下漏翻。
func L(_ key: String) -> String {
    NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
}

/// 带位置占位符的本地化：模板用 {0}、{1} 表示参数，译文可以自由调整语序
func L(_ key: String, _ args: [String]) -> String {
    var text = NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
    for (index, arg) in args.enumerated() {
        text = text.replacingOccurrences(of: "{\(index)}", with: arg)
    }
    return text
}

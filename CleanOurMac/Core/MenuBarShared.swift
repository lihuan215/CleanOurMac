import Foundation

/// 主程序与独立菜单栏进程之间共享的常量与 UserDefaults 套件。
/// 使用具名 suite（无需 App Group），ad-hoc 签名下同样可用。
enum MenuBarShared {
    static let suiteName = "com.cleanourmac.shared"
    static let helperBundleIdentifier = "com.cleanourmac.menu"
    static let helperAppName = "CleanOurMacMenu"

    /// 用户主动点击「退出菜单栏」后写入，避免主程序把 helper 再次拉起
    static let userQuitKey = "menuBarHelperUserQuit"
    /// helper 请求主程序打开设置窗口的时间戳；由主程序消费一次后清除
    static let openSettingsRequestKey = "menuBarHelperOpenSettingsRequest"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    static func isUserQuit(_ defaults: UserDefaults = MenuBarShared.defaults) -> Bool {
        defaults.bool(forKey: userQuitKey)
    }

    static func setUserQuit(_ value: Bool, defaults: UserDefaults = MenuBarShared.defaults) {
        defaults.set(value, forKey: userQuitKey)
    }

    /// helper 点击「设置…」：记录请求时间，由主程序启动或收到通知后打开设置
    static func requestOpenSettings(defaults: UserDefaults = MenuBarShared.defaults) {
        defaults.set(Date().timeIntervalSince1970, forKey: openSettingsRequestKey)
    }

    /// 消费一次打开设置请求；超过有效期（默认 15 秒）的陈旧请求直接忽略
    static func consumeOpenSettingsRequest(within interval: TimeInterval = 15) -> Bool {
        let defaults = MenuBarShared.defaults
        guard let stamp = defaults.object(forKey: openSettingsRequestKey) as? Double else { return false }
        defaults.removeObject(forKey: openSettingsRequestKey)
        return Date().timeIntervalSince1970 - stamp <= interval
    }
}

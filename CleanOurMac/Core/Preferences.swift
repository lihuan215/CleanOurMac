import SwiftUI
import AppKit

/// 全局偏好设置：通知、计划清理、引导状态
@MainActor
final class Preferences: ObservableObject {
    static let shared = Preferences()

    private let defaults = UserDefaults.standard

    /// 清理前二次确认
    @Published var confirmBeforeClean: Bool {
        didSet { defaults.set(confirmBeforeClean, forKey: Keys.confirm) }
    }

    /// 是否允许通过辅助功能在 App Store 更新页自动点击「更新」（默认开启，保持静默更新体验）
    @Published var appStoreAutoUpdate: Bool {
        didSet { defaults.set(appStoreAutoUpdate, forKey: Keys.appStoreAutoUpdate) }
    }

    @Published var notificationsEnabled: Bool {
        didSet { defaults.set(notificationsEnabled, forKey: Keys.notifications) }
    }

    @Published var scheduledEnabled: Bool {
        didSet { defaults.set(scheduledEnabled, forKey: Keys.scheduledEnabled) }
    }

    /// 0...23
    @Published var scheduledHour: Int {
        didSet { defaults.set(scheduledHour, forKey: Keys.scheduledHour) }
    }

    /// 0...59
    @Published var scheduledMinute: Int {
        didSet { defaults.set(scheduledMinute, forKey: Keys.scheduledMinute) }
    }

    @Published var onboardingDone: Bool {
        didSet { defaults.set(onboardingDone, forKey: Keys.onboarding) }
    }

    /// 最近一次计划清理的时间，用于设置页展示
    @Published var lastScheduledRun: Date? {
        didSet { defaults.set(lastScheduledRun, forKey: Keys.lastScheduledRun) }
    }

    private enum Keys {
        static let legacyAppearance = "appearance"
        static let confirm = "confirmBeforeClean"
        static let appStoreAutoUpdate = "appStoreAutoUpdate"
        static let notifications = "notificationsEnabled"
        static let scheduledEnabled = "scheduledEnabled"
        static let scheduledHour = "scheduledHour"
        static let scheduledMinute = "scheduledMinute"
        static let onboarding = "onboardingDone"
        static let lastScheduledRun = "lastScheduledRun"
    }

    private init() {
        // 已移除浅色皮肤、试运行与旧内置菜单栏设置，清掉旧版残留偏好
        defaults.removeObject(forKey: Keys.legacyAppearance)
        defaults.removeObject(forKey: "collapsedNavGroups")
        defaults.removeObject(forKey: "previewOnly")
        defaults.removeObject(forKey: "menuBarShowsMetrics")
        defaults.removeObject(forKey: "menuBarShowsCPU")
        defaults.removeObject(forKey: "menuBarShowsMemory")
        defaults.removeObject(forKey: "menuBarShowsNetwork")
        defaults.removeObject(forKey: "menuBarHelperEnabled")
        confirmBeforeClean = defaults.object(forKey: Keys.confirm) as? Bool ?? true
        appStoreAutoUpdate = defaults.object(forKey: Keys.appStoreAutoUpdate) as? Bool ?? true
        notificationsEnabled = defaults.object(forKey: Keys.notifications) as? Bool ?? true
        scheduledEnabled = defaults.object(forKey: Keys.scheduledEnabled) as? Bool ?? false
        scheduledHour = defaults.object(forKey: Keys.scheduledHour) as? Int ?? 10
        scheduledMinute = defaults.object(forKey: Keys.scheduledMinute) as? Int ?? 0
        onboardingDone = defaults.object(forKey: Keys.onboarding) as? Bool ?? false
        lastScheduledRun = defaults.object(forKey: Keys.lastScheduledRun) as? Date
    }

    /// 应用统一使用深色皮肤：深紫玻璃 + 洋红高光是产品识别，浅色配色仍保留在 Theme 中备用
    func applyAppearance() {
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    var scheduledTimeText: String {
        String(format: "%02d:%02d", scheduledHour, scheduledMinute)
    }
}

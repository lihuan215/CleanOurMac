import SwiftUI
import AppKit

/// 全局偏好设置：试运行、通知、计划清理、引导状态
@MainActor
final class Preferences: ObservableObject {
    static let shared = Preferences()

    private let defaults = UserDefaults.standard

    /// 清理前二次确认
    @Published var confirmBeforeClean: Bool {
        didSet { defaults.set(confirmBeforeClean, forKey: Keys.confirm) }
    }

    /// 试运行：只报告将要删除什么，不真的删除
    @Published var previewOnly: Bool {
        didSet { defaults.set(previewOnly, forKey: Keys.preview) }
    }

    /// 状态栏显示 CPU / 内存 / 网络（默认只显示图标）
    @Published var menuBarShowsMetrics: Bool {
        didSet {
            defaults.set(menuBarShowsMetrics, forKey: Keys.menuBarMetrics)
            StatusModel.shared.setMenuBarEnabled(menuBarShowsMetrics)
        }
    }

    @Published var menuBarShowsCPU: Bool {
        didSet { defaults.set(menuBarShowsCPU, forKey: Keys.menuBarCPU) }
    }

    @Published var menuBarShowsMemory: Bool {
        didSet { defaults.set(menuBarShowsMemory, forKey: Keys.menuBarMemory) }
    }

    @Published var menuBarShowsNetwork: Bool {
        didSet { defaults.set(menuBarShowsNetwork, forKey: Keys.menuBarNetwork) }
    }

    /// 是否允许通过辅助功能在 App Store 更新页自动点击「更新」（默认关闭，只打开更新页）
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
        static let preview = "previewOnly"
        static let menuBarMetrics = "menuBarShowsMetrics"
        static let menuBarCPU = "menuBarShowsCPU"
        static let menuBarMemory = "menuBarShowsMemory"
        static let menuBarNetwork = "menuBarShowsNetwork"
        static let appStoreAutoUpdate = "appStoreAutoUpdate"
        static let notifications = "notificationsEnabled"
        static let scheduledEnabled = "scheduledEnabled"
        static let scheduledHour = "scheduledHour"
        static let scheduledMinute = "scheduledMinute"
        static let onboarding = "onboardingDone"
        static let lastScheduledRun = "lastScheduledRun"
    }

    private init() {
        // 已移除浅色皮肤选项，清掉旧版存下的外观偏好与旧侧栏展开状态
        defaults.removeObject(forKey: Keys.legacyAppearance)
        defaults.removeObject(forKey: "collapsedNavGroups")
        confirmBeforeClean = defaults.object(forKey: Keys.confirm) as? Bool ?? true
        previewOnly = defaults.object(forKey: Keys.preview) as? Bool ?? false
        menuBarShowsMetrics = defaults.object(forKey: Keys.menuBarMetrics) as? Bool ?? false
        menuBarShowsCPU = defaults.object(forKey: Keys.menuBarCPU) as? Bool ?? true
        menuBarShowsMemory = defaults.object(forKey: Keys.menuBarMemory) as? Bool ?? true
        menuBarShowsNetwork = defaults.object(forKey: Keys.menuBarNetwork) as? Bool ?? true
        appStoreAutoUpdate = defaults.object(forKey: Keys.appStoreAutoUpdate) as? Bool ?? false
        notificationsEnabled = defaults.object(forKey: Keys.notifications) as? Bool ?? true
        scheduledEnabled = defaults.object(forKey: Keys.scheduledEnabled) as? Bool ?? false
        scheduledHour = defaults.object(forKey: Keys.scheduledHour) as? Int ?? 10
        scheduledMinute = defaults.object(forKey: Keys.scheduledMinute) as? Int ?? 0
        onboardingDone = defaults.object(forKey: Keys.onboarding) as? Bool ?? false
        lastScheduledRun = defaults.object(forKey: Keys.lastScheduledRun) as? Date
        // 冷启动时恢复菜单栏指标采样
        StatusModel.shared.setMenuBarEnabled(menuBarShowsMetrics)
    }

    /// 应用统一使用深色皮肤
    func applyAppearance() {
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    var scheduledTimeText: String {
        String(format: "%02d:%02d", scheduledHour, scheduledMinute)
    }
}

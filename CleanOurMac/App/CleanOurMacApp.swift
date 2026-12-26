import SwiftUI
import AppKit

@main
struct CleanOurMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState()

    var body: some Scene {
        Window("CleanOurMac", id: "main") {
            RootView()
                .environmentObject(state)
                .environmentObject(HistoryStore.shared)
                .frame(minWidth: 1020, minHeight: 660)
                .onAppear {
                    DockVisibility.showDockIcon()
                    // dev 运行（非 bundle）时也能正常前置窗口
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            AppCommands(state: state)
        }

        Settings {
            SettingsView()
        }
    }
}

/// 菜单栏命令：模块快捷跳转与帮助入口
struct AppCommands: Commands {
    let state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}

        CommandMenu(L("前往")) {
            moduleButton(L("概览"), .dashboard, key: "1")
            moduleButton(L("智能扫描"), .smartCare, key: "2")
            moduleButton(L("系统垃圾"), .cleanup, key: "3")
            moduleButton(L("大文件"), .largeFiles, key: "4")
            moduleButton(L("重复文件"), .duplicates, key: "5")
            moduleButton(L("相似图片"), .similarImages, key: "6")
            moduleButton(L("隐私清理"), .privacy, key: "7")
            moduleButton(L("应用卸载"), .uninstaller, key: "8")
            moduleButton(L("应用更新"), .updater, key: "9")
            Divider()
            moduleButton(L("邮件附件"), .mailAttachments)
            moduleButton(L("登录项"), .loginItems)
            moduleButton(L("扩展"), .extensions)
            moduleButton(L("磁盘分析"), .spaceLens)
            moduleButton(L("系统维护"), .optimize)
            moduleButton(L("系统状态"), .status)
            moduleButton(L("活动记录"), .activity)
        }

        CommandGroup(after: .appInfo) {
            Button(L("检查更新…")) {
                AppUpdater.shared.checkForUpdates()
            }
        }

        CommandGroup(after: .sidebar) {
            Button(state.sidebarCollapsed ? L("显示边栏") : L("隐藏边栏")) {
                state.sidebarCollapsed.toggle()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
        }

        CommandGroup(after: .help) {
            Divider()
            Button(L("重新查看首次引导")) {
                Preferences.shared.onboardingDone = false
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
                NotificationCenter.default.post(name: .showOnboarding, object: nil)
            }
        }
    }

    @ViewBuilder
    private func moduleButton(_ title: String, _ module: Module, key: Character? = nil) -> some View {
        if let key {
            Button(title) { navigate(to: module) }
                .keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        } else {
            Button(title) { navigate(to: module) }
        }
    }

    private func navigate(to module: Module) {
        state.module = module
        DockVisibility.showDockIcon()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settingsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 单元测试以本 App 为宿主启动，跳过菜单栏采样、废纸篓监看等副作用
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }

        // 独立菜单栏 helper 请求打开设置窗口
        settingsObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.cleanourmac.showSettings"),
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                DockVisibility.showDockIcon()
                NSApp.activate(ignoringOtherApps: true)
                NotificationCenter.default.post(name: .showSettingsRequested, object: nil)
            }
        }

        // 统一使用深色外观（深紫玻璃 + 洋红高光是产品识别）
        Preferences.shared.applyAppearance()
        // 从脚本或调试器直接启动可执行文件时 Dock 可能拿不到 Bundle 图标，这里显式设置一次
        NSApp.applicationIconImage = AppInfo.icon

        // 计划清理：静默跑一次就退出，不显示主界面
        if CommandLine.arguments.contains(CleanScheduler.launchArgument) {
            NSApp.setActivationPolicy(.accessory)
            Task {
                await CleanScheduler.shared.performScheduledClean()
                // 静默模式下没有未保存状态，直接退出比走 terminate 更可靠
                // （直接由 launchd 启动时 NSApp.terminate 可能不生效）
                exit(EXIT_SUCCESS)
            }
            return
        }

        // 启动 Sparkle 自更新（单元测试与静默计划清理不启动）
        _ = AppUpdater.shared

        // 每天最多一次的后台更新检查与本地通知提醒
        Task { await UpdateBackgroundCheck.checkIfDue() }

        // 独立菜单栏状态面板：注册登录项、拉起并监听其意外退出
        MenuBarHelper.shared.start()

        // 计划任务自愈：应用换了安装位置或登陆项被删掉时自动重装
        Task { @MainActor in
            CleanScheduler.shared.reconcileIfNeeded()
        }

        // 监看废纸篓：拖入 .app 时提示可以顺带卸载残留
        TrashSentinel.shared.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            DockVisibility.showDockIcon()
        }
        return true
    }

    /// 退出时不拦截任何确认
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        .terminateNow
    }

    /// 退出主程序（⌘Q / Dock 右键退出 / 菜单退出）时一并退出菜单栏 helper
    func applicationWillTerminate(_ notification: Notification) {
        // 静默计划清理进程没有启动 helper，也不能把它连带杀掉
        guard !CommandLine.arguments.contains(CleanScheduler.launchArgument) else { return }
        MenuBarHelper.shared.stopForAppQuit()
    }
}

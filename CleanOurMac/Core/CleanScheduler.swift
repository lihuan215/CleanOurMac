import Foundation
import AppKit
import UserNotifications

/// 计划清理：通过 ~/Library/LaunchAgents 里的登陆项，在指定时间以
/// `--scheduled-clean` 参数静默启动本体，跑一次安全规则的快速清理
@MainActor
final class CleanScheduler: ObservableObject {
    static let shared = CleanScheduler()

    /// 取消扫描后残留状态用不到，这里只负责注册与状态展示
    @Published private(set) var statusText = L("计划清理已关闭")
    @Published private(set) var errorText: String?

    /// 静默执行时的启动参数
    static let launchArgument = "--scheduled-clean"

    /// 计划清理只支持安装在「应用程序」文件夹的固定路径
    static let installedAppPath = "/Applications/CleanOurMac.app"
    static let installedExecutablePath = "/Applications/CleanOurMac.app/Contents/MacOS/CleanOurMac"

    /// 应用是否位于固定的安装位置（符号链接解析后比较）
    static func isInstalledLocation(_ appPath: String) -> Bool {
        URL(fileURLWithPath: appPath).resolvingSymlinksInPath().standardizedFileURL.path == installedAppPath
    }

    /// 计划清理已开启，但应用被移出了「应用程序」文件夹
    @Published private(set) var needsReinstall = false

    private let label = "com.cleanourmac.app.autoclean"
    private var prefs: Preferences { Preferences.shared }

    private var isInInstalledLocation: Bool {
        Self.isInstalledLocation(AppInfo.appPath)
    }

    private var agentURL: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library")
        return base
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    private init() {
        refreshStatus()
    }

    // MARK: - 状态

    /// 同步刷新（设置页 onAppear 直接调用，不做子进程查询）
    func refreshStatus() {
        guard prefs.scheduledEnabled else {
            needsReinstall = false
            statusText = L("计划清理已关闭")
            return
        }
        guard isInInstalledLocation else {
            // 设置页打开时顺手校验位置并给出重装提示
            reconcileIfNeeded()
            return
        }
        if FileManager.default.fileExists(atPath: agentURL.path), !needsRepair() {
            needsReinstall = false
            statusText = L("已启用：每天 {0} 自动清理（由登录项触发，睡眠期间会在唤醒后补跑）", [String(describing: (prefs.scheduledTimeText))])
        } else {
            // 设置页打开时顺手自愈，不必让用户手动重切开关
            reconcileIfNeeded()
        }
    }

    // MARK: - 自愈

    /// 开关已开但登陆项丢失、指向旧位置，或应用不在「应用程序」文件夹时修复或提示重装
    func reconcileIfNeeded() {
        guard prefs.scheduledEnabled else { return }
        guard isInInstalledLocation else {
            // 应用已离开 /Applications：旧登陆项指向失效路径，直接移除并提示重新安装
            if FileManager.default.fileExists(atPath: agentURL.path) {
                uninstallAgent()
            }
            needsReinstall = true
            errorText = nil
            statusText = L("计划清理需要重新安装：应用不在「应用程序」文件夹")
            return
        }
        guard needsRepair() else {
            needsReinstall = false
            return
        }
        do {
            try installAgent()
            needsReinstall = false
            errorText = nil
            statusText = L("已启用：每天 {0} 自动清理（后台任务已自动修复）", [String(describing: (prefs.scheduledTimeText))])
        } catch {
            needsReinstall = false
            errorText = L("无法修复计划任务：{0}", [String(describing: (error.localizedDescription))])
            statusText = L("计划任务注册失败")
        }
    }

    /// 逐一比对固定的可执行文件路径、启动参数与触发时间，任一不符都视为需要重装
    private func needsRepair() -> Bool {
        guard let data = try? Data(contentsOf: agentURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let arguments = plist["ProgramArguments"] as? [String],
              let executable = arguments.first,
              executable == Self.installedExecutablePath,
              arguments.count >= 2, arguments[1] == Self.launchArgument,
              let calendar = plist["StartCalendarInterval"] as? [String: Any] else {
            return true
        }
        return calendar["Hour"] as? Int != prefs.scheduledHour
            || calendar["Minute"] as? Int != prefs.scheduledMinute
    }

    // MARK: - 注册 / 注销

    /// 根据当前设置写入或移除登陆项，切换开关与调整时间都会调用
    func updateSchedule() {
        errorText = nil
        guard prefs.scheduledEnabled else {
            uninstallAgent()
            needsReinstall = false
            statusText = L("计划清理已关闭")
            return
        }
        guard isInInstalledLocation else {
            reconcileIfNeeded()
            return
        }

        do {
            try installAgent()
            needsReinstall = false
            statusText = L("已启用：每天 {0} 自动清理（由登录项触发，睡眠期间会在唤醒后补跑）", [String(describing: (prefs.scheduledTimeText))])
        } catch {
            errorText = L("无法注册计划任务：{0}", [String(describing: (error.localizedDescription))])
            statusText = L("计划任务注册失败")
        }
    }

    private func installAgent() throws {
        guard isInInstalledLocation else {
            throw NSError(domain: "CleanOurMac", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L("请将 CleanOurMac 移动到「应用程序」文件夹后重新打开，计划清理会自动恢复")])
        }
        let executable = Self.installedExecutablePath
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw NSError(domain: "CleanOurMac", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L("找不到可执行文件路径")])
        }

        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable, Self.launchArgument],
            "StartCalendarInterval": [
                "Hour": prefs.scheduledHour,
                "Minute": prefs.scheduledMinute
            ],
            "RunAtLoad": false,
            "ProcessType": "Background",
            "LowPriorityIO": true
        ]

        let directory = agentURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: agentURL, options: .atomic)

        // 先卸载旧任务再重新加载，保证时间改动立即生效
        _ = bootout()
        let result = runLaunchctl(["bootstrap", domainTarget, agentURL.path])
        if result.status != 0, !result.output.isEmpty {
            // 已经加载过的任务 bootstrap 会报 “already bootstrapped”，不算失败
            if !result.output.contains("already") && !result.output.contains("Bootstrap failed: 5") {
                throw NSError(domain: "CleanOurMac", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: result.output
                                .trimmingCharacters(in: .whitespacesAndNewlines)])
            }
        }
    }

    private func uninstallAgent() {
        _ = bootout()
        try? FileManager.default.removeItem(at: agentURL)
    }

    private var domainTarget: String {
        "gui/\(getuid())"
    }

    private func bootout() -> Shell.Result {
        runLaunchctl(["bootout", "\(domainTarget)/\(label)"])
    }

    /// launchctl 必须同步执行：注册结果要立刻反馈给设置页
    private func runLaunchctl(_ args: [String]) -> Shell.Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return Shell.Result(status: -1, output: error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Shell.Result(
            status: process.terminationStatus,
            output: String(data: data, encoding: .utf8) ?? ""
        )
    }

    // MARK: - 静默执行

    /// `--scheduled-clean` 启动时调用：跑一次快速清理，发通知，然后退出
    func performScheduledClean() async {
        // 主应用已经在前台运行时不再并发启动第二个清理进程，避免两边同时删除/抢授权弹窗
        let anotherInstanceRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == AppInfo.bundleID && $0.processIdentifier != getpid()
        }
        if anotherInstanceRunning { return }
        prefs.lastScheduledRun = Date()

        let outcome = await QuickClean.run(label: L("计划清理")) { _ in }

        guard prefs.notificationsEnabled else { return }
        let report = outcome.report
        let body: String
        if report.preview {
            body = L("试运行模式：本可释放 {0}（{1} 项），未实际删除", [String(describing: (Format.bytes(report.freed))), String(describing: (report.removedCount))])
        } else if report.removedCount == 0 {
            body = outcome.scanned > 0 ? L("命中的条目都需要管理员权限，本次未删除") : L("没有发现可清理的系统垃圾")
        } else {
            body = L("已释放 {0}，移除 {1} 项", [String(describing: (Format.bytes(report.freed))), String(describing: (report.removedCount))])
        }
        await Self.postNotification(title: L("CleanOurMac 计划清理完成"), body: body)
    }

    // MARK: - 通知

    /// 当前的系统通知授权状态，设置页据此展示真实状态
    static func notificationAuthorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    static func requestNotificationPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        do {
            return try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            return false
        }
    }

    static func postNotification(title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = await requestNotificationPermission()
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "cleanourmac.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }
}

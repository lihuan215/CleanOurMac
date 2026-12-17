import Foundation
import AppKit

enum AppInfo {
    static var name: String { "CleanOurMac" }

    /// 应用图标：从 Bundle 读取（优先系统解析好的图标，其次 AppIcon.icns）
    @MainActor
    static var icon: NSImage {
        if !appPath.isEmpty, FileManager.default.fileExists(atPath: appPath) {
            let workspaceIcon = NSWorkspace.shared.icon(forFile: appPath)
            if workspaceIcon.size.width > 0 {
                return workspaceIcon
            }
        }
        if let path = Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
           let image = NSImage(contentsOfFile: path) {
            return image
        }
        return NSApp.applicationIconImage
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    static var versionText: String { "v\(version)" }

    static var bundleID: String {
        Bundle.main.bundleIdentifier ?? "com.cleanourmac.app"
    }

    static var executablePath: String {
        Bundle.main.executableURL?.path ?? CommandLine.arguments.first ?? ""
    }

    static var appPath: String {
        Bundle.main.bundleURL.path
    }
}

/// 诊断日志：把反馈问题需要的基本运行信息汇总成本地文本，导出到“下载”目录
enum Diagnostics {
    @MainActor
    static func export() -> URL? {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let target = downloads.appendingPathComponent(
            L("CleanOurMac-诊断日志-{0}.txt", [String(describing: (formatter.string(from: Date())))])
        )
        do {
            try report().write(to: target, atomically: true, encoding: .utf8)
            return target
        } catch {
            return nil
        }
    }

    @MainActor
    private static func report() -> String {
        let prefs = Preferences.shared
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = [
            L("CleanOurMac 诊断日志"),
            L("生成时间：{0}", [String(describing: (stamp.string(from: Date())))]),
            L("应用：{0} {1}（{2}）", [String(describing: (AppInfo.name)), String(describing: (AppInfo.version)), String(describing: (AppInfo.build))]),
            L("Bundle ID：{0}", [String(describing: (AppInfo.bundleID))]),
            L("安装位置：{0}", [String(describing: (AppInfo.appPath))]),
            "",
            L("系统：macOS {0}", [String(describing: (ProcessInfo.processInfo.operatingSystemVersionString))]),
            L("架构：{0}", [String(describing: (architecture))])
        ]

        if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()) {
            let total = (attributes[.systemSize] as? NSNumber)?.int64Value ?? 0
            let free = (attributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
            lines.append(L("磁盘：总计 {0}，可用 {1}", [String(describing: (Format.bytes(total))), String(describing: (Format.bytes(free)))]))
        }

        lines += [
            "",
            L("试运行模式：{0}", [String(describing: (prefs.previewOnly ? L("开启") : L("关闭")))]),
            L("清理前确认：{0}", [String(describing: (prefs.confirmBeforeClean ? L("开启") : L("关闭")))]),
            L("系统通知：{0}", [String(describing: (prefs.notificationsEnabled ? L("开启") : L("关闭")))]),
            L("菜单栏指标：{0}", [String(describing: (prefs.menuBarShowsMetrics ? L("开启") : L("关闭")))]),
            L("计划清理：{0}", [String(describing: (prefs.scheduledEnabled ? L("开启，每天 {0}", [String(describing: (prefs.scheduledTimeText))]) : L("关闭")))]),
            L("计划任务状态：{0}", [String(describing: (CleanScheduler.shared.statusText))]),
            L("完全磁盘访问：{0}", [String(describing: (FullDiskAccess.probe().title))]),
            "",
            L("最近活动记录（最多 10 条）：")
        ]

        let records = HistoryStore.shared.records.prefix(10)
        if records.isEmpty {
            lines.append(L("（暂无）"))
        } else {
            for record in records {
                lines.append("- \(stamp.string(from: record.date)) [\(record.kind.rawValue)] "
                    + L("{0}：{1}", [String(describing: (record.title)), String(describing: (record.detail))]))
            }
        }

        lines += [
            "",
            L("说明：本文件仅包含上面的运行状态，不含任何文件内容或个人数据。")
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    private static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }
}

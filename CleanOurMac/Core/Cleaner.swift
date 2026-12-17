import Foundation
import AppKit

extension Notification.Name {
    /// 清理过程中出现失败项，由根视图统一提示
    static let cleanReportDidFail = Notification.Name("cleanReportDidFail")
}

/// 失败通知的载体（NotificationCenter 的 object 需要引用类型）
final class CleanFailureNotice: NSObject, Identifiable {
    let id = UUID()
    let report: CleanReport

    init(_ report: CleanReport) {
        self.report = report
    }
}

/// 删除执行器：默认走废纸篓，系统路径走一次授权批量删除
enum Cleaner {
    /// 把条目移到废纸篓（可撤销）；越权或失败时回退到管理员删除
    static func trash(_ entries: [ScanEntry]) async -> CleanReport {
        var report = CleanReport()

        // 排除项永不删除
        let allowed = entries.filter { !ExclusionStore.shared.isExcluded($0.url) }
        report.skipped = entries.count - allowed.count

        // 安全边界校验：受保护路径、越界路径与符号链接逃逸在删除前直接拦截
        var targets: [(entry: ScanEntry, url: URL)] = []
        for entry in allowed {
            let verdict = DeletionGuard.authorize(entry.url)
            if let safeURL = verdict.url {
                targets.append((entry, safeURL))
            } else {
                report.failures.append((entry.path, verdict.reason ?? L("安全校验未通过：受保护路径")))
            }
        }

        let preview = await MainActor.run { Preferences.shared.previewOnly }
        if preview {
            report.preview = true
            report.freed = targets.reduce(0) { $0 + $1.entry.size }
            report.removed = targets.map { $0.entry.path }
            notifyFailures(report)
            return report
        }

        var needsAdmin: [(entry: ScanEntry, url: URL)] = []

        for target in targets {
            let entry = target.entry
            // 删除前再校验一次，避免扫描后路径被替换
            let verdict = DeletionGuard.authorize(target.url)
            guard let safeURL = verdict.url else {
                report.failures.append((entry.path, verdict.reason ?? L("安全校验未通过：受保护路径")))
                continue
            }
            // 沙盒容器受 TCC 保护，没有完全磁盘访问权限时系统会拒绝删除
            if requiresFullDiskAccess(safeURL), FullDiskAccess.probe() != .granted {
                report.failures.append((entry.path, L("需要完全磁盘访问权限才能清理其他应用的容器，请先授权后重试")))
                continue
            }
            // 废纸篓里的条目直接彻底删除（对已在废纸篓中的项目再次 trashItem 没有意义）
            if isInTrash(safeURL) {
                do {
                    try FileManager.default.removeItem(at: safeURL)
                    report.freed += entry.size
                    report.removed.append(entry.path)
                } catch {
                    // 已在废纸篓内且无法删除时如实报错，不升级为管理员永久删除
                    report.failures.append((entry.path, error.localizedDescription))
                }
                continue
            }
            do {
                var resulting: NSURL?
                try FileManager.default.trashItem(at: safeURL, resultingItemURL: &resulting)
                if let resulting = resulting as URL? {
                    report.trashMap[entry.path] = resulting.path
                }
                report.trashedBytes += entry.size
                report.freed += entry.size
                report.removed.append(entry.path)
            } catch {
                if requiresFullDiskAccess(safeURL) {
                    report.failures.append((entry.path, error.localizedDescription))
                } else if isUnderHome(safeURL) {
                    // 用户主目录内的文件移入废纸篓失败时只报错，绝不升级为管理员永久删除
                    report.failures.append((entry.path, error.localizedDescription))
                } else {
                    needsAdmin.append((entry, safeURL))
                }
            }
        }

        if !needsAdmin.isEmpty {
            let result = await Privileged.remove(paths: needsAdmin.map { $0.url.path })
            if result.ok {
                for item in needsAdmin {
                    report.freed += item.entry.size
                    report.removed.append(item.entry.path)
                }
            } else {
                let cancelled = result.status == -128
                for item in needsAdmin {
                    // 再确认一次是否真的还在
                    if FS.exists(item.url) {
                        let reason = cancelled ? L("已取消授权，未清理") : (result.output.isEmpty ? L("删除失败") : result.output)
                        report.failures.append((item.entry.path, reason))
                    } else {
                        report.freed += item.entry.size
                        report.removed.append(item.entry.path)
                    }
                }
            }
        }

        if !report.preview { await MainActor.run { SafeScanCache.shared.invalidate() } }
        notifyFailures(report)
        return report
    }

    /// 卸载：应用本体 + 残留文件一起进废纸篓
    static func uninstall(app: InstalledApp, leftovers: [ScanEntry],
                          selectedLoginItemNames: Set<String>? = nil) async -> CleanReport {
        let allowedLeftovers = leftovers.filter { !ExclusionStore.shared.isExcluded($0.url) }
        let entries = allowedLeftovers + [
            ScanEntry(url: app.url, size: app.size, modified: nil, isDirectory: true)
        ]

        var report = CleanReport()
        report.skipped = leftovers.count - allowedLeftovers.count

        // 安全边界校验：受保护路径与越界路径直接拦截
        var targets: [(entry: ScanEntry, url: URL)] = []
        for entry in entries {
            let verdict = DeletionGuard.authorize(entry.url)
            if let safeURL = verdict.url {
                targets.append((entry, safeURL))
            } else {
                report.failures.append((entry.path, verdict.reason ?? L("安全校验未通过：受保护路径")))
            }
        }

        let preview = await MainActor.run { Preferences.shared.previewOnly }
        if preview {
            report.preview = true
            report.freed = targets.reduce(0) { $0 + $1.entry.size }
            report.removed = targets.map { $0.entry.path }
            notifyFailures(report)
            return report
        }

        // 先退出正在运行的应用及其内置辅助进程，否则移入废纸篓后进程仍会驻留
        await terminateProcesses(of: app)
        // 提前读取应用内置组件信息，便于应用本体移除后再清理关联登录项
        let appComponents = AppScanner.components(of: app)
        // 先停掉用户域里待删除的 LaunchAgent 服务
        await bootoutUserServices(in: targets.map(\.url))

        // 先用当前用户权限尝试移到废纸篓：/Applications 对管理员用户可写，
        // 大多数应用本体与 ~/Library 残留都不需要管理员密码；
        // 只有确实无权处理的条目才合并进一次授权，避免每次卸载都弹密码框
        var adminEntries: [(entry: ScanEntry, url: URL)] = []

        for target in targets {
            let entry = target.entry
            // 删除前再校验一次，避免扫描后路径被替换
            let verdict = DeletionGuard.authorize(target.url)
            guard let safeURL = verdict.url else {
                report.failures.append((entry.path, verdict.reason ?? L("安全校验未通过：受保护路径")))
                continue
            }
            // 沙盒容器受 TCC 保护，没有完全磁盘访问权限时系统会拒绝删除
            if requiresFullDiskAccess(safeURL), FullDiskAccess.probe() != .granted {
                report.failures.append((entry.path, L("需要完全磁盘访问权限才能清理其他应用的容器，请先授权后重试")))
                continue
            }
            do {
                var resulting: NSURL?
                try FileManager.default.trashItem(at: safeURL, resultingItemURL: &resulting)
                if let resulting = resulting as URL? {
                    report.trashMap[entry.path] = resulting.path
                }
                report.trashedBytes += entry.size
                report.freed += entry.size
                report.removed.append(entry.path)
            } catch {
                if requiresFullDiskAccess(safeURL) || isUnderHome(safeURL) {
                    report.failures.append((entry.path, error.localizedDescription))
                } else {
                    adminEntries.append((entry, safeURL))
                }
            }
        }

        if !adminEntries.isEmpty {
            let uid = String(getuid())
            let bootouts = systemBootoutCommands(for: adminEntries.map(\.url), uid: uid)
            let paths = adminEntries.map { Quote.shell($0.url.path) }.joined(separator: " ")
            let command = (bootouts + ["/bin/rm -rf \(paths) 2>&1"]).joined(separator: "; ")
            let result = await Privileged.run(
                command,
                prompt: L("CleanOurMac 需要管理员权限来移除系统级残留（如 /Library 下的共享文件）。此操作会永久删除，无法从废纸篓恢复。")
            )
            if result.ok {
                for item in adminEntries {
                    report.freed += item.entry.size
                    report.removed.append(item.entry.path)
                }
            } else {
                let cancelled = result.status == -128
                for item in adminEntries {
                    if FS.exists(item.url) {
                        let reason = cancelled ? L("已取消授权，未移除") : (result.output.isEmpty ? L("删除失败") : result.output)
                        report.failures.append((item.entry.path, reason))
                    } else {
                        report.freed += item.entry.size
                        report.removed.append(item.entry.path)
                    }
                }
            }
        }

        // 只有应用本体确实被移除后才清理登录项与后台服务，
        // 避免因管理员授权被取消导致「应用还在、登录项却先被删掉」的非原子结果
        if !FS.exists(app.url) {
            await LoginItems.cleanupForUninstall(appName: app.name, bundleID: app.bundleID,
                                                 appURL: app.url,
                                                 selectedLoginItemNames: selectedLoginItemNames,
                                                 precomputedComponents: appComponents)
        }

        if !report.preview { await MainActor.run { SafeScanCache.shared.invalidate() } }
        notifyFailures(report)
        return report
    }

    private static func launchdLabel(of url: URL) -> String? {
        let path = url.standardizedFileURL.path
        if path.contains("/PrivilegedHelperTools/") {
            return url.lastPathComponent
        }
        guard url.pathExtension == "plist",
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data, format: nil
              ) as? [String: Any],
              let label = plist["Label"] as? String, !label.isEmpty else { return nil }
        return label
    }

    private static func isUserLaunchAgent(_ url: URL) -> Bool {
        let home = NSHomeDirectory()
        let path = url.standardizedFileURL.path
        return path.hasPrefix(home + "/Library/LaunchAgents/")
            || path.hasPrefix("/Library/LaunchAgents/")
    }

    private static func bootoutUserServices(in urls: [URL]) async {
        let uid = String(getuid())
        var labels = Set<String>()
        for url in urls where isUserLaunchAgent(url) {
            if let label = launchdLabel(of: url) { labels.insert(label) }
        }
        for label in labels {
            _ = await Shell.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
        }
    }

    private static func systemBootoutCommands(for urls: [URL], uid: String) -> [String] {
        var commands: [String] = []
        var seen = Set<String>()
        for url in urls {
            let path = url.standardizedFileURL.path
            let label = launchdLabel(of: url) ?? url.deletingPathExtension().lastPathComponent
            guard !label.isEmpty else { continue }
            let domain: String
            if path.hasPrefix("/Library/LaunchDaemons/") || path.hasPrefix("/Library/PrivilegedHelperTools/") {
                domain = "system"
            } else if path.hasPrefix("/Library/LaunchAgents/") {
                domain = "gui/\(uid)"
            } else {
                continue
            }
            let target = "\(domain)/\(label)"
            guard seen.insert(target).inserted else { continue }
            commands.append("launchctl bootout \(Quote.shell(target)) 2>/dev/null || true")
        }
        return commands
    }

    private static func isInTrash(_ url: URL) -> Bool {
        let home = NSHomeDirectory()
        return url.standardizedFileURL.path.hasPrefix(home + "/.Trash/")
    }

    /// 用户主目录内的条目应始终可撤回（移入废纸篓），失败时不能回退为管理员永久删除
    private static func isUnderHome(_ url: URL) -> Bool {
        let home = NSHomeDirectory()
        return url.standardizedFileURL.path.hasPrefix(home + "/")
    }

    /// 其他应用的沙盒容器、Safari 与邮件数据受 TCC 保护，需要完全磁盘访问权限才能删除
    private static func requiresFullDiskAccess(_ url: URL) -> Bool {
        let home = NSHomeDirectory()
        let path = url.standardizedFileURL.path
        return path.hasPrefix(home + "/Library/Containers/")
            || path.hasPrefix(home + "/Library/Group Containers/")
            || path.hasPrefix(home + "/Library/Safari/")
            || path.hasPrefix(home + "/Library/Mail/")
            || path.hasPrefix(home + "/Library/Mail Downloads/")
    }

    /// 退出应用与其 bundle 内的辅助进程（登录项、菜单栏组件等）
    private static func terminateProcesses(of app: InstalledApp) async {
        let bundlePath = app.url.standardizedFileURL.path
        let currentPID = getpid()
        var pids = Set<pid_t>()

        for running in NSWorkspace.shared.runningApplications {
            guard running.processIdentifier != currentPID else { continue }
            let bundle = running.bundleURL?.standardizedFileURL.path ?? ""
            let executable = running.executableURL?.standardizedFileURL.path ?? ""
            if running.bundleIdentifier == app.bundleID
                || bundle == bundlePath || bundle.hasPrefix(bundlePath + "/")
                || executable == bundlePath || executable.hasPrefix(bundlePath + "/") {
                pids.insert(running.processIdentifier)
            }
        }

        // 兜底：内置登录项/后台辅助进程不一定出现在 runningApplications 中
        // 用可执行文件路径（comm）匹配，避免误杀仅在命令行参数里提到该 bundle 的其他进程
        let ps = await Shell.run("/bin/ps", ["-axo", "pid=,comm="])
        if ps.ok {
            let marker = bundlePath + "/"
            for line in ps.output.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard let space = trimmed.firstIndex(of: " "),
                      let pid = pid_t(trimmed[..<space]),
                      pid != currentPID else { continue }
                let executable = trimmed[trimmed.index(after: space)...]
                    .trimmingCharacters(in: .whitespaces)
                if executable.hasPrefix(marker) {
                    pids.insert(pid)
                }
            }
        }

        guard !pids.isEmpty else { return }
        for pid in pids { kill(pid, SIGTERM) }
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if pids.allSatisfy({ kill($0, 0) != 0 }) { return }
        }
        for pid in pids where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    /// 失败项不只一闪而过的提示，而是交给根视图展示完整原因
    private static func notifyFailures(_ report: CleanReport) {
        guard !report.failures.isEmpty else { return }
        let notice = CleanFailureNotice(report)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .cleanReportDidFail, object: notice)
        }
    }
}

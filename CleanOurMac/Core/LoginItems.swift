import Foundation

/// 一条登录项或后台服务
struct LoginItem: Identifiable {
    enum Kind {
        case loginApp
        case launchAgent
        case launchDaemon

        var title: String {
            switch self {
            case .loginApp: return L("登录 App")
            case .launchAgent: return L("启动代理")
            case .launchDaemon: return L("启动守护")
            }
        }
    }

    let id: String
    /// 主标题，例如应用名或 Label
    let name: String
    /// plist 中的 Label
    let label: String?
    let path: String?
    let plistURL: URL?
    let kind: Kind
    /// 用户 / 系统
    let scope: String
    var enabled: Bool
    let runAtLoad: Bool
    let keepAlive: Bool
    let program: String?
    let hidden: Bool

    var detail: String {
        if let program, !program.isEmpty { return program }
        return path ?? ""
    }
}

/// 应用关联的系统登录项（用于卸载前展示与选择）
struct AppLoginItem: Identifiable, Hashable {
    let name: String
    let path: String?

    var id: String { name + "|" + (path ?? "") }
}

/// 登录项与后台服务管理
enum LoginItems {
    struct Snapshot {
        var items: [LoginItem] = []
        var loginAppsError: String?
    }

    struct ActionResult {
        let ok: Bool
        let message: String
    }

    private static var uid: String { String(getuid()) }

    // MARK: - 读取

    static func load() async -> Snapshot {
        async let disabled = disabledLabels()
        async let apps = loginApps()
        let disabledSet = await disabled
        let (items, error) = await apps

        var all = scanLaunchItems(disabled: disabledSet)
        all.append(contentsOf: items)
        all.sort {
            if $0.enabled != $1.enabled { return $0.enabled && !$1.enabled }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }

        return Snapshot(items: all, loginAppsError: error)
    }

    private static func disabledLabels() async -> Set<String> {
        let result = await Shell.run("/bin/launchctl", ["print-disabled", "gui/\(uid)"])
        guard result.ok else { return [] }
        var labels: Set<String> = []
        for line in result.output.components(separatedBy: "\n") {
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2 else { continue }
            let key = parts[0]
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("true") { labels.insert(key) }
        }
        return labels
    }

    private static func scanLaunchItems(disabled: Set<String>) -> [LoginItem] {
        let home = NSHomeDirectory()
        let sources: [(path: String, kind: LoginItem.Kind, scope: String)] = [
            ("\(home)/Library/LaunchAgents", .launchAgent, "用户"),
            ("/Library/LaunchAgents", .launchAgent, "本机"),
            ("/Library/LaunchDaemons", .launchDaemon, "本机")
        ]

        var items: [LoginItem] = []
        var seen: Set<String> = []

        for source in sources {
            let directory = URL(fileURLWithPath: source.path, isDirectory: true)
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in files where url.pathExtension == "plist" {
                guard !seen.contains(url.path) else { continue }
                guard let data = try? Data(contentsOf: url),
                      let plist = try? PropertyListSerialization.propertyList(
                        from: data, options: [], format: nil
                      ) as? [String: Any] else { continue }
                seen.insert(url.path)

                let label = (plist["Label"] as? String) ?? url.deletingPathExtension().lastPathComponent
                let program = (plist["Program"] as? String)
                    ?? (plist["ProgramArguments"] as? [String])?.first
                let runAtLoad = plist["RunAtLoad"] as? Bool ?? false
                let keepAlive: Bool
                if let flag = plist["KeepAlive"] as? Bool {
                    keepAlive = flag
                } else {
                    keepAlive = plist["KeepAlive"] != nil
                }
                let plistDisabled = plist["Disabled"] as? Bool ?? false
                let enabled = !plistDisabled && !disabled.contains(label)

                // 名称优先使用可执行文件名，方便用户辨认
                let display = program.map { URL(fileURLWithPath: $0).lastPathComponent } ?? label

                items.append(LoginItem(
                    id: url.path,
                    name: display,
                    label: label,
                    path: url.path,
                    plistURL: url,
                    kind: source.kind,
                    scope: source.scope,
                    enabled: enabled,
                    runAtLoad: runAtLoad,
                    keepAlive: keepAlive,
                    program: program,
                    hidden: false
                ))
            }
        }
        return items
    }

    // MARK: - 登录 App

    private static let loginAppsScript = """
    tell application "System Events"
        set output to ""
        repeat with entry_ in login items
            set entryName to name of entry_
            set entryPath to ""
            try
                set entryPath to POSIX path of (path of entry_)
            end try
            if hidden of entry_ then
                set entryFlag to "1"
            else
                set entryFlag to "0"
            end if
            set output to output & entryName & tab & entryPath & tab & entryFlag & linefeed
        end repeat
    end tell
    return output
    """

    private static func loginApps() async -> ([LoginItem], String?) {
        let result = await Shell.run("/usr/bin/osascript", ["-e", loginAppsScript])
        guard result.ok else {
            UserDefaults.standard.set(true, forKey: "automationDenied")
            return ([], L("无法读取登录 App，请在「系统设置 › 隐私与安全性 › 自动化」中允许控制 System Events"))
        }
        UserDefaults.standard.set(false, forKey: "automationDenied")

        var items: [LoginItem] = []
        for line in result.output.components(separatedBy: "\n") where !line.isEmpty {
            let fields = line.components(separatedBy: "\t")
            guard let name = fields.first, !name.isEmpty else { continue }
            let path = fields.count > 1 ? fields[1] : ""
            let hidden = fields.count > 2 && fields[2].trimmingCharacters(in: .whitespaces) == "1"
            items.append(LoginItem(
                id: "app:\(name)",
                name: name,
                label: nil,
                path: path.isEmpty ? nil : path,
                plistURL: nil,
                kind: .loginApp,
                scope: "用户",
                enabled: true,
                runAtLoad: true,
                keepAlive: false,
                program: path.isEmpty ? nil : path,
                hidden: hidden
            ))
        }
        return (items, nil)
    }

    // MARK: - 操作

    /// 启用 / 停用后台服务
    static func setEnabled(_ item: LoginItem, enabled: Bool) async -> ActionResult {
        guard let label = item.label, let plist = item.plistURL else {
            return ActionResult(ok: false, message: L("缺少服务信息"))
        }
        let domain = item.kind == .launchDaemon ? "system" : "gui/\(uid)"

        if item.kind == .launchDaemon {
            let command: String
            let service = Quote.shell("\(domain)/\(label)")
            if enabled {
                command = "launchctl enable \(service); launchctl bootstrap \(domain) \(Quote.shell(plist.path)) 2>/dev/null; true"
            } else {
                command = "launchctl bootout \(service) 2>/dev/null; launchctl disable \(service)"
            }
            let result = await Privileged.run(command, prompt: L("需要管理员权限来调整后台服务。"))
            return ActionResult(ok: result.ok, message: result.ok ? L("已更新服务状态") : result.output)
        }

        if enabled {
            let enableResult = await Shell.run("/bin/launchctl", ["enable", "\(domain)/\(label)"])
            guard enableResult.ok else {
                return ActionResult(ok: false, message: enableResult.output)
            }
            // 服务可能已经加载，只有非「已加载」类错误才视为启用失败
            let bootstrap = await Shell.run("/bin/launchctl", ["bootstrap", domain, plist.path])
            if !bootstrap.ok,
               !bootstrap.output.contains("already"),
               !bootstrap.output.contains("Bootstrap failed: 5") {
                return ActionResult(ok: false,
                                    message: bootstrap.output.isEmpty ? L("操作失败") : bootstrap.output)
            }
            return ActionResult(ok: true, message: L("已启用 {0}", [String(describing: (item.name))]))
        } else {
            _ = await Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
            let disableResult = await Shell.run("/bin/launchctl", ["disable", "\(domain)/\(label)"])
            return ActionResult(ok: disableResult.ok,
                                message: disableResult.ok ? L("已停用 {0}", [String(describing: (item.name))]) : disableResult.output)
        }
    }

    /// 删除后台服务（移除 plist）
    static func removePlist(_ item: LoginItem) async -> ActionResult {
        guard let label = item.label, let plist = item.plistURL else {
            return ActionResult(ok: false, message: L("缺少服务信息"))
        }
        // 只允许删除 LaunchAgents / LaunchDaemons 下的直接 plist 文件
        let verdict = DeletionGuard.authorizeLaunchdPlist(plist)
        guard let safePlist = verdict.url else {
            return ActionResult(ok: false, message: verdict.reason ?? L("安全校验未通过：受保护路径"))
        }
        let domain = item.kind == .launchDaemon ? "system" : "gui/\(uid)"
        let service = Quote.shell("\(domain)/\(label)")

        if item.scope == "本机" {
            // 系统级服务需要一次授权：既停掉服务也删掉配置文件
            let command = "launchctl bootout \(service) 2>/dev/null; rm -rf \(Quote.shell(safePlist.path))"
            let result = await Privileged.run(command, prompt: L("CleanOurMac 需要管理员权限来移除后台服务配置，将永久删除该 plist 文件。"))
            return ActionResult(ok: result.ok, message: result.ok ? L("已移除 {0}", [String(describing: (item.name))]) : result.output)
        }

        _ = await Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
        do {
            try FileManager.default.trashItem(at: safePlist, resultingItemURL: nil)
            return ActionResult(ok: true, message: L("已移除 {0}", [String(describing: (item.name))]))
        } catch {
            return ActionResult(ok: false, message: error.localizedDescription)
        }
    }

    /// 移除登录 App
    static func removeLoginApp(named name: String) async -> ActionResult {
        let script = """
        tell application "System Events"
            delete login item "\(Quote.appleScript(name))"
        end tell
        """
        let result = await Shell.run("/usr/bin/osascript", ["-e", script])
        return ActionResult(ok: result.ok, message: result.ok ? L("已移除 {0}", [String(describing: (name))]) : result.output)
    }

    /// 读取系统“登录项”列表（名称 + 路径）
    private static func systemLoginItems() async -> [(name: String, path: String)] {
        let result = await Shell.run("/usr/bin/osascript", ["-e", loginAppsScript])
        guard result.ok else { return [] }
        var items: [(name: String, path: String)] = []
        for line in result.output.components(separatedBy: "\n") where !line.isEmpty {
            let fields = line.components(separatedBy: "\t")
            guard let name = fields.first, !name.isEmpty else { continue }
            let path = fields.count > 1 ? fields[1] : ""
            items.append((name, path))
        }
        return items
    }

    /// 查找属于该应用的系统登录项，用于卸载界面展示
    static func matchingAppLoginItems(appName: String, bundleID: String, appURL: URL) async -> [AppLoginItem] {
        let all = await systemLoginItems()
        guard !all.isEmpty else { return [] }

        var names = Set([appName, appURL.deletingPathExtension().lastPathComponent])
        if FileManager.default.fileExists(atPath: appURL.path) {
            let app = InstalledApp(url: appURL, name: appName, bundleID: bundleID,
                                   version: "", modified: nil, size: 0)
            names.formUnion(AppScanner.components(of: app).map(\.name))
        }
        let lowerNames = Set(names.filter { !$0.isEmpty }.map { $0.lowercased() })
        let bundlePath = appURL.standardizedFileURL.path

        return all.compactMap { item in
            let nameMatch = lowerNames.contains(item.name.lowercased())
            let pathMatch = !item.path.isEmpty
                && (item.path == bundlePath || item.path.hasPrefix(bundlePath + "/"))
            guard nameMatch || pathMatch else { return nil }
            return AppLoginItem(name: item.name, path: item.path.isEmpty ? nil : item.path)
        }
    }

    /// 卸载应用时一并清理其登录项与已加载的 launchd 服务
    /// - Parameter selectedLoginItemNames: 界面上勾选的登录项；nil 表示按应用身份自动匹配全部
    static func cleanupForUninstall(appName: String, bundleID: String, appURL: URL,
                                    selectedLoginItemNames: Set<String>? = nil) async {
        let components: [(id: String, name: String)]
        if FileManager.default.fileExists(atPath: appURL.path) {
            let app = InstalledApp(url: appURL, name: appName, bundleID: bundleID,
                                   version: "", modified: nil, size: 0)
            components = AppScanner.components(of: app)
        } else {
            components = []
        }

        var ids = Set([bundleID])
        ids.formUnion(components.map(\.id))
        ids = ids.filter { !$0.isEmpty }

        var names = Set([appName, appURL.deletingPathExtension().lastPathComponent])
        names.formUnion(components.map(\.name))
        names = names.filter { !$0.isEmpty }

        await bootoutLoadedJobs(ids: ids)
        await removeSystemLoginItems(names: names, bundlePath: appURL.standardizedFileURL.path,
                                     selectedNames: selectedLoginItemNames)
    }

    /// 停止仍加载在用户 launchd 域中的服务（包括应用注册的 SMLoginItem application.<bundleID>.*）
    private static func bootoutLoadedJobs(ids: Set<String>) async {
        guard !ids.isEmpty else { return }
        let list = await Shell.run("/bin/launchctl", ["list"])
        guard list.ok else { return }
        let lowerIDs = ids.map { $0.lowercased() }
        let uid = String(getuid())

        var labels = Set<String>()
        for line in list.output.components(separatedBy: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let label = parts.last, !label.isEmpty else { continue }
            let lower = label.lowercased()
            let matched = lowerIDs.contains { id in
                lower == id
                    || lower.hasPrefix(id + ".")
                    || lower.hasPrefix("application." + id + ".")
                    || lower.contains("." + id + ".")
            }
            if matched { labels.insert(label) }
        }
        for label in labels {
            _ = await Shell.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
        }
    }

    /// 删除系统“登录项”里属于该应用或其内置组件的条目
    private static func removeSystemLoginItems(names: Set<String>, bundlePath: String,
                                               selectedNames: Set<String>?) async {
        guard !names.isEmpty || !bundlePath.isEmpty else { return }
        let entries = await systemLoginItems()
        guard !entries.isEmpty else { return }
        let lowerNames = Set(names.map { $0.lowercased() })
        let selectedLower: Set<String>? = selectedNames.map { Set($0.map { $0.lowercased() }) }

        for item in entries {
            let nameMatch: Bool
            let pathMatch: Bool
            if let selectedLower {
                nameMatch = selectedLower.contains(item.name.lowercased())
                pathMatch = false
            } else {
                nameMatch = lowerNames.contains(item.name.lowercased())
                pathMatch = !item.path.isEmpty
                    && (item.path == bundlePath || item.path.hasPrefix(bundlePath + "/"))
            }
            guard nameMatch || pathMatch else { continue }

            let deleteScript = "tell application \"System Events\" to delete login item \"\(Quote.appleScript(item.name))\""
            _ = await Shell.run("/usr/bin/osascript", ["-e", deleteScript])
        }
    }

    /// 添加登录 App
    static func addLoginApp(path: String) async -> ActionResult {
        let script = """
        tell application "System Events"
            make login item at end with properties {path:"\(Quote.appleScript(path))", hidden:false}
        end tell
        """
        let result = await Shell.run("/usr/bin/osascript", ["-e", script])
        return ActionResult(ok: result.ok, message: result.ok ? L("已添加登录项") : result.output)
    }
}

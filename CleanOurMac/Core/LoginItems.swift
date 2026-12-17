import Foundation
import AppKit
import Security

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

    /// 失效原因：指向的程序不存在、宿主应用已删除，或关联的主应用已删除
    enum BrokenReason: String, Equatable {
        case missingProgram
        case missingApp
        case missingAssociatedApp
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
    /// 当前是否已加载运行，以及对应进程 PID
    var pid: Int32? = nil
    /// 失效原因（程序缺失或宿主应用已删除）
    var brokenReason: BrokenReason? = nil
    /// 可执行文件的签名归属（Team ID 或签名标识）
    var signature: String? = nil
    /// plist 中声明的关联应用 Bundle ID
    var associatedBundleIDs: [String] = []
    /// 所属应用名称与路径（用于展示应用名与图标）
    var appName: String? = nil
    var appURL: URL? = nil

    var isBroken: Bool { brokenReason != nil }

    var detail: String {
        if let program, !program.isEmpty { return program }
        return path ?? ""
    }
}

/// 系统「登录项与扩展」（BTM）中的后台项（只读展示）
struct BackgroundTaskItem: Identifiable, Hashable {
    let id: String
    let name: String
    let type: String
    let enabled: Bool
    let path: String?
    /// URL 指向的程序或应用已不存在
    var targetMissing = false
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
        /// 移入废纸篓后的路径（用于活动记录还原）
        var trashedPath: String? = nil
    }

    private static var uid: String { String(getuid()) }

    // MARK: - 读取

    static func load() async -> Snapshot {
        async let disabled = disabledLabels()
        async let apps = loginApps()
        async let pids = runningPIDs()
        let disabledSet = await disabled
        let (items, error) = await apps
        let running = await pids

        var all = scanLaunchItems(disabled: disabledSet)
        all.append(contentsOf: items)
        for index in all.indices {
            if let label = all[index].label, let pid = running[label] {
                all[index].pid = pid
            }
        }
        all = await markReceiptOrphans(all)
        all = await resolveAssociatedApps(all)
        all.sort {
            if $0.enabled != $1.enabled { return $0.enabled && !$1.enabled }
            let lhs = $0.appName ?? $0.name
            let rhs = $1.appName ?? $1.name
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }

        return Snapshot(items: all, loginAppsError: error)
    }

    /// 读取系统「登录项与扩展」（BTM）后台项，仅用于只读展示；管理需前往系统设置
    static func backgroundTasks() async -> [BackgroundTaskItem] {
        let result = await Shell.run("/usr/bin/sfltool", ["dumpbtm"], timeout: 15)
        guard result.ok else { return [] }
        return parseBackgroundTasks(result.output)
    }

    static func parseBackgroundTasks(_ output: String) -> [BackgroundTaskItem] {
        var items: [BackgroundTaskItem] = []
        var seen = Set<String>()
        let skipTypes: Set<String> = ["developer", "smart card"]
        for block in output.components(separatedBy: "\n #") {
            var name = ""
            var type = ""
            var disposition = ""
            var path = ""
            for rawLine in block.components(separatedBy: "\n") {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("Name:") {
                    let value = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if value != "(null)" { name = value }
                } else if line.hasPrefix("Type:") {
                    let value = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    type = value.components(separatedBy: " (").first?.trimmingCharacters(in: .whitespaces) ?? value
                } else if line.hasPrefix("Disposition:") {
                    disposition = line
                } else if line.hasPrefix("URL:") {
                    let value = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
                    if value != "(null)" { path = value }
                }
            }
            if path.hasPrefix("file://"), let url = URL(string: path) {
                path = url.path
            }
            guard !path.isEmpty, path.hasPrefix("/") else { continue }
            if skipTypes.contains(type) || path.hasPrefix("/System/") || path.hasPrefix("/usr/") { continue }
            let enabled = disposition.contains("[enabled")
            let displayName = name.isEmpty ? URL(fileURLWithPath: path).lastPathComponent : name
            let id = path + "|" + type
            guard seen.insert(id).inserted else { continue }
            let exists = FileManager.default.fileExists(atPath: path)
            items.append(BackgroundTaskItem(id: id, name: displayName, type: type,
                                            enabled: enabled, path: path,
                                            targetMissing: !exists))
        }
        return items.sorted {
            if $0.targetMissing != $1.targetMissing { return $0.targetMissing }
            if $0.enabled != $1.enabled { return $0.enabled }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// 当前已加载的后台服务及其 PID（launchctl list 第一列为 PID，- 表示未运行）
    private static func runningPIDs() async -> [String: Int32] {
        let result = await Shell.run("/bin/launchctl", ["list"], timeout: 10)
        guard result.ok else { return [:] }
        var map: [String: Int32] = [:]
        for line in result.output.components(separatedBy: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 3, let pid = Int32(parts[0]), pid > 0 else { continue }
            if let label = parts.last { map[label] = pid }
        }
        return map
    }

    private static func disabledLabels() async -> Set<String> {
        async let gui = disabledLabels(in: "gui/\(uid)")
        async let system = disabledLabels(in: "system")
        return await gui.union(system)
    }

    private static func disabledLabels(in domain: String) async -> Set<String> {
        let result = await Shell.run("/bin/launchctl", ["print-disabled", domain], timeout: 10)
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

    // MARK: - 失效检测

    /// 检查 launchd 配置的执行程序是否仍然有效
    /// - 仅检查绝对路径与 `~` 开头的路径；相对路径或命令名无法可靠判断，不做臆测
    /// - 程序位于 `.app` 内时，区分宿主应用已被删除（`missingApp`）与程序本身缺失（`missingProgram`）
    /// - Parameter runsAsRoot: LaunchDaemon 由 root 运行。当前用户无权执行但 root 可执行的文件（如 0544 的特权助手）不应判为失效
    static func inspectProgram(_ rawProgram: String?, runsAsRoot: Bool = true) -> (cleanPath: String?, hostAppPath: String?, broken: LoginItem.BrokenReason?) {
        guard let raw = rawProgram?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return (nil, nil, nil)
        }
        guard raw.hasPrefix("/") || raw.hasPrefix("~") else {
            return (raw, nil, nil)
        }
        let expanded = (raw as NSString).expandingTildeInPath
        let host = hostAppPath(in: expanded)
        let programExists = executableProgramExists(atPath: expanded, runsAsRoot: runsAsRoot)
        if let host, !FileManager.default.fileExists(atPath: host) {
            return (expanded, host, .missingApp)
        }
        if !programExists {
            return (expanded, host, .missingProgram)
        }
        return (expanded, host, nil)
    }

    /// 判断路径是否为可执行文件而非目录
    private static func executableProgramExists(atPath path: String, runsAsRoot: Bool) -> Bool {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        if !runsAsRoot {
            return fm.isExecutableFile(atPath: path)
        }
        // root 只要文件任意一位带执行权限即可执行；不能用当前用户的 X_OK 判断
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attrs = try? fm.attributesOfItem(atPath: resolved),
              let type = attrs[.type] as? FileAttributeType, type != .typeDirectory,
              let permissions = (attrs[.posixPermissions] as? NSNumber)?.intValue else {
            return false
        }
        return permissions & 0o111 != 0
    }

    /// 安装包收据登记的顶层应用路径（`Applications/Foo.app`）
    static func receiptAppPaths(fromFiles output: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for rawLine in output.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("Applications/"), line.hasSuffix(".app") else { continue }
            let parts = line.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2, parts.count <= 3, parts[0] == "Applications" else { continue }
            let path = "/" + line
            if seen.insert(path).inserted { result.append(path) }
        }
        return result
    }

    /// 安装包登记的应用已全部不存在时返回缺失路径；任意一个仍在则返回空
    static func missingReceiptApps(fromFiles output: String,
                                   exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [String] {
        let paths = receiptAppPaths(fromFiles: output)
        guard !paths.isEmpty else { return [] }
        let missing = paths.filter { !exists($0) }
        return missing.count == paths.count ? missing : []
    }

    /// 从 `pkgutil --file-info` 输出中解析安装包 ID
    static func parsePackageID(fromFileInfo output: String) -> String? {
        for rawLine in output.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("pkgid:") else { continue }
            let value = line.dropFirst("pkgid:".count).trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { return value }
        }
        return nil
    }

    /// 有关联应用到声明但已安装应用与宿主应用都不存在时，判定关联应用已删除
    static func associatedAppIsMissing(bundleIDs: [String], installedBundleIDs: Set<String>, hostAppExists: Bool) -> Bool {
        guard !bundleIDs.isEmpty, !hostAppExists else { return false }
        let installed = Set(installedBundleIDs.map { $0.lowercased() })
        return !bundleIDs.contains { installed.contains($0.lowercased()) }
    }

    /// 通过安装包收据检查：登录项所属安装包登记的主应用是否已被删除
    private static func markReceiptOrphans(_ items: [LoginItem]) async -> [LoginItem] {
        var result = items
        var filesByPackage: [String: String] = [:]
        var packageByPath: [String: String] = [:]

        for index in result.indices {
            guard result[index].brokenReason == nil, result[index].kind != .loginApp else { continue }
            var candidates: [String] = []
            if let plist = result[index].plistURL?.path { candidates.append(plist) }
            if let program = result[index].program, program.hasPrefix("/") { candidates.append(program) }
            guard !candidates.isEmpty else { continue }

            var pkgid: String?
            for path in candidates {
                if let cached = packageByPath[path] {
                    pkgid = cached
                    break
                }
                let info = await Shell.run("/usr/sbin/pkgutil", ["--file-info", path], timeout: 5)
                guard info.ok, let parsed = parsePackageID(fromFileInfo: info.output) else { continue }
                packageByPath[path] = parsed
                pkgid = parsed
                break
            }
            guard let pkgid else { continue }

            let files: String
            if let cached = filesByPackage[pkgid] {
                files = cached
            } else {
                let list = await Shell.run("/usr/sbin/pkgutil", ["--files", pkgid], timeout: 5)
                guard list.ok else { continue }
                filesByPackage[pkgid] = list.output
                files = list.output
            }

            guard let missing = missingReceiptApps(fromFiles: files).first else { continue }
            result[index].brokenReason = .missingAssociatedApp
            result[index].appName = URL(fileURLWithPath: missing).deletingPathExtension().lastPathComponent
        }
        return result
    }

    private struct AppMatch {
        let name: String
        let url: URL
    }

    private static func appMatch(at url: URL) -> AppMatch? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if let app = AppScanner.readApp(url) {
            return AppMatch(name: app.name, url: url)
        }
        var name = url.deletingPathExtension().lastPathComponent
        if let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
            if let display = plist["CFBundleDisplayName"] as? String, !display.isEmpty {
                name = display
            } else if let bundleName = plist["CFBundleName"] as? String, !bundleName.isEmpty {
                name = bundleName
            }
        }
        return AppMatch(name: name, url: url)
    }

    /// 解析每个登录项所属的应用：优先已安装应用，其次程序所在的 `.app`
    private static func resolveAssociatedApps(_ items: [LoginItem]) async -> [LoginItem] {
        let installed = AppScanner.installedApps()
        var byBundleID: [String: InstalledApp] = [:]
        for app in installed where byBundleID[app.bundleID.lowercased()] == nil {
            byBundleID[app.bundleID.lowercased()] = app
        }
        var result = items
        var bundleCache: [String: AppMatch?] = [:]
        var pathCache: [String: AppMatch?] = [:]

        func matchForBundleID(_ raw: String) -> AppMatch? {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard id.contains("."), !id.hasSuffix(".plist") else { return nil }
            let key = id.lowercased()
            if let cached = bundleCache[key] { return cached }
            var match: AppMatch?
            if let app = byBundleID[key] {
                match = AppMatch(name: app.name, url: app.url)
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                match = LoginItems.appMatch(at: url)
            }
            bundleCache[key] = match
            return match
        }

        func matchForAppPath(_ path: String) -> AppMatch? {
            guard path.hasSuffix(".app") else { return nil }
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if let cached = pathCache[resolved] { return cached }
            let match = LoginItems.appMatch(at: URL(fileURLWithPath: path))
            pathCache[resolved] = match
            return match
        }

        for index in result.indices {
            let item = result[index]

            if item.kind == .loginApp {
                if let path = item.path {
                    let candidate = path.hasSuffix(".app") ? path : hostAppPath(in: path)
                    if let candidate, let match = matchForAppPath(candidate) {
                        result[index].appName = match.name
                        result[index].appURL = match.url
                    }
                }
                continue
            }

            if item.brokenReason == .missingAssociatedApp, item.appName != nil {
                // 已由安装包收据确定缺失的主应用名称，保留该名称
                continue
            }

            if item.brokenReason == .missingApp {
                if item.appName == nil, let program = item.program,
                   let host = hostAppPath(in: program) {
                    result[index].appName = URL(fileURLWithPath: host).deletingPathExtension().lastPathComponent
                }
                continue
            }

            if item.brokenReason == nil, !item.associatedBundleIDs.isEmpty {
                let owner = item.associatedBundleIDs.compactMap { matchForBundleID($0) }.first
                let host = item.program.flatMap { hostAppPath(in: $0) }
                let hostExists = host.map { FileManager.default.fileExists(atPath: $0) } ?? false
                if let owner {
                    result[index].appName = owner.name
                    result[index].appURL = owner.url
                    continue
                }
                if associatedAppIsMissing(bundleIDs: item.associatedBundleIDs,
                                          installedBundleIDs: Set(byBundleID.keys),
                                          hostAppExists: hostExists) {
                    result[index].brokenReason = .missingAssociatedApp
                    continue
                }
            }

            if let label = item.label, let match = matchForBundleID(label) {
                result[index].appName = match.name
                result[index].appURL = match.url
            } else if let program = item.program,
                      let host = hostAppPath(in: program),
                      let match = matchForAppPath(host) {
                result[index].appName = match.name
                result[index].appURL = match.url
            }
        }
        return result
    }

    /// 从路径中提取第一个以 `.app` 结尾的组件作为宿主应用路径
    static func hostAppPath(in path: String) -> String? {
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let index = components.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return "/" + components[0...index].joined(separator: "/")
    }

    /// 检查系统「登录 App」指向的路径是否存在（空路径不做判断）
    static func inspectLoginApp(path: String?) -> LoginItem.BrokenReason? {
        guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        guard raw.hasPrefix("/") || raw.hasPrefix("~") else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        return FileManager.default.fileExists(atPath: expanded) ? nil : .missingApp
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
                // 检查程序或宿主应用是否已不存在；LaunchDaemon 以 root 权限运行
                let inspected = inspectProgram(program, runsAsRoot: source.kind == .launchDaemon)
                let signature = inspected.broken == nil ? signatureLabel(for: inspected.cleanPath ?? program) : nil
                let associated = (plist["AssociatedBundleIdentifiers"] as? [String] ?? [])
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }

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
                    hidden: false,
                    brokenReason: inspected.broken,
                    signature: signature,
                    associatedBundleIDs: associated
                ))
            }
        }
        return items
    }

    /// 读取可执行文件的签名归属（Team ID 优先，其次签名标识）
    private static func signatureLabel(for program: String?) -> String? {
        guard let program, program.hasPrefix("/"), FileManager.default.fileExists(atPath: program) else {
            return nil
        }
        let url = URL(fileURLWithPath: program)
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        if let team = dict[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
            return L("签名 {0}", [String(describing: (team))])
        }
        if let identifier = dict[kSecCodeInfoIdentifier as String] as? String, !identifier.isEmpty {
            return L("签名 {0}", [String(describing: (identifier))])
        }
        return nil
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
            let broken = inspectLoginApp(path: path.isEmpty ? nil : path)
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
                hidden: hidden,
                brokenReason: broken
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
                // bootstrap 失败但服务已经加载（launchctl print 成功）时视为成功，避免吞掉真实错误
                command = "launchctl enable \(service); launchctl bootstrap \(domain) \(Quote.shell(plist.path)) 2>&1 || launchctl print \(service) >/dev/null 2>&1"
            } else {
                command = "launchctl bootout \(service) 2>/dev/null; launchctl disable \(service)"
            }
            let result = await Privileged.run(command, prompt: L("需要管理员权限来调整后台服务。"))
            return ActionResult(ok: result.ok, message: result.ok ? L("已更新服务状态") : result.output)
        }

        if enabled {
            let enableResult = await Shell.run("/bin/launchctl", ["enable", "\(domain)/\(label)"], timeout: 10)
            guard enableResult.ok else {
                return ActionResult(ok: false, message: enableResult.output)
            }
            // 服务可能已经加载；bootstrap 返回失败时用 launchctl print 复核真实状态
            let bootstrap = await Shell.run("/bin/launchctl", ["bootstrap", domain, plist.path], timeout: 10)
            if !bootstrap.ok, !bootstrap.output.contains("already") {
                let check = await Shell.run("/bin/launchctl", ["print", "\(domain)/\(label)"], timeout: 10)
                if !check.ok {
                    return ActionResult(ok: false,
                                        message: bootstrap.output.isEmpty ? L("操作失败") : bootstrap.output)
                }
            }
            return ActionResult(ok: true, message: L("已启用 {0}", [String(describing: (item.name))]))
        } else {
            _ = await Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"], timeout: 10)
            let disableResult = await Shell.run("/bin/launchctl", ["disable", "\(domain)/\(label)"], timeout: 10)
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

        if item.scope == "本机" {
            // 系统级服务需要一次授权：既停掉服务也删掉配置文件；删除前先在应用内保留一份备份
            let backup = LoginItemBackupStore.createBackup(of: safePlist, label: label)
            let command = removalCommand(domain: domain, label: label, plistPath: safePlist.path)
            let result = await Privileged.run(command, prompt: L("CleanOurMac 需要管理员权限来移除后台服务配置，将永久删除该 plist 文件（会在应用内保留备份）。"))
            if result.ok, let backup {
                LoginItemBackupStore.add(backup)
            } else if let backup {
                // 未实际删除时清理临时备份文件，避免残留
                LoginItemBackupStore.remove(backup)
            }
            return ActionResult(ok: result.ok, message: result.ok ? L("已移除 {0}", [String(describing: (item.name))]) : result.output)
        }

        _ = await Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
        do {
            var resulting: NSURL?
            try FileManager.default.trashItem(at: safePlist, resultingItemURL: &resulting)
            return ActionResult(ok: true, message: L("已移除 {0}", [String(describing: (item.name))]),
                                trashedPath: (resulting as URL?)?.path)
        } catch {
            return ActionResult(ok: false, message: error.localizedDescription)
        }
    }

    /// 单条后台服务停止并删除配置的命令片段
    static func removalCommand(domain: String, label: String, plistPath: String) -> String {
        "launchctl bootout \(Quote.shell("\(domain)/\(label)")) 2>/dev/null; rm -rf \(Quote.shell(plistPath))"
    }

    /// 批量移除后台服务配置
    /// - 用户级项目直接移入废纸篓
    /// - 系统级项目合并为一次管理员授权，避免逐条弹密码框
    static func removePlistsBatch(_ items: [LoginItem]) async -> [String: ActionResult] {
        guard !items.isEmpty else { return [:] }
        var results: [String: ActionResult] = [:]
        var systemEntries: [(item: LoginItem, label: String, safePlist: URL, backup: LoginItemBackup?)] = []

        for item in items {
            guard let label = item.label, let plist = item.plistURL else {
                results[item.id] = ActionResult(ok: false, message: L("缺少服务信息"))
                continue
            }
            let verdict = DeletionGuard.authorizeLaunchdPlist(plist)
            guard let safePlist = verdict.url else {
                results[item.id] = ActionResult(ok: false, message: verdict.reason ?? L("安全校验未通过：受保护路径"))
                continue
            }
            if item.scope == "本机" {
                systemEntries.append((item, label, safePlist,
                                      LoginItemBackupStore.createBackup(of: safePlist, label: label)))
            } else {
                results[item.id] = await removePlist(item)
            }
        }

        guard !systemEntries.isEmpty else { return results }

        let commands = systemEntries.map { entry -> String in
            let domain = entry.item.kind == .launchDaemon ? "system" : "gui/\(uid)"
            return removalCommand(domain: domain, label: entry.label, plistPath: entry.safePlist.path)
        }
        let result = await Privileged.run(
            commands.joined(separator: "; "),
            prompt: L("CleanOurMac 需要管理员权限来移除所选系统后台服务配置，将永久删除所选 plist 文件（会在应用内保留备份）。")
        )
        if result.ok {
            for entry in systemEntries {
                if let backup = entry.backup {
                    LoginItemBackupStore.add(backup)
                }
                results[entry.item.id] = ActionResult(ok: true, message: L("已移除 {0}", [String(describing: (entry.item.name))]))
            }
        } else {
            for entry in systemEntries {
                if let backup = entry.backup {
                    LoginItemBackupStore.remove(backup)
                }
                results[entry.item.id] = ActionResult(ok: false, message: result.output)
            }
        }
        return results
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
    /// - Parameter precomputedComponents: 应用本体被删除前预先读取的内置组件（登录项 / XPC / Helper）
    static func cleanupForUninstall(appName: String, bundleID: String, appURL: URL,
                                    selectedLoginItemNames: Set<String>? = nil,
                                    precomputedComponents: [(id: String, name: String)]? = nil) async {
        let components: [(id: String, name: String)]
        if let precomputedComponents {
            components = precomputedComponents
        } else if FileManager.default.fileExists(atPath: appURL.path) {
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

/// 已移除的系统级后台服务配置备份
struct LoginItemBackup: Codable, Identifiable {
    let id: UUID
    let originalPath: String
    let backupPath: String
    let label: String
    let date: Date
}

/// 系统级后台服务 plist 的备份与恢复
enum LoginItemBackupStore {
    private static let lock = NSLock()

    private static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("CleanOurMac/LoginBackups", isDirectory: true)
    }

    private static var indexURL: URL {
        supportDirectory.appendingPathComponent("index.json")
    }

    static func all() -> [LoginItemBackup] {
        lock.lock()
        defer { lock.unlock() }
        return loadUnlocked()
    }

    static func createBackup(of plist: URL, label: String) -> LoginItemBackup? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: plist.path) else { return nil }
        do {
            try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            let id = UUID()
            let dest = supportDirectory.appendingPathComponent("\(id.uuidString)-\(plist.lastPathComponent)")
            try fm.copyItem(at: plist, to: dest)
            return LoginItemBackup(id: id, originalPath: plist.path, backupPath: dest.path,
                                   label: label, date: Date())
        } catch {
            return nil
        }
    }

    static func add(_ record: LoginItemBackup) {
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        list.removeAll { $0.id == record.id || $0.originalPath == record.originalPath }
        list.insert(record, at: 0)
        saveUnlocked(list)
    }

    static func remove(_ record: LoginItemBackup) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(atPath: record.backupPath)
        var list = loadUnlocked()
        list.removeAll { $0.id == record.id }
        saveUnlocked(list)
    }

    static func restore(_ record: LoginItemBackup) async -> (ok: Bool, message: String?) {
        guard FileManager.default.fileExists(atPath: record.backupPath) else {
            return (false, L("备份文件不存在"))
        }
        let destination = record.originalPath
        if FileManager.default.fileExists(atPath: destination) {
            return (false, L("目标位置已存在同名文件"))
        }
        if destination.hasPrefix("/Library/") || destination.hasPrefix("/private/") {
            let directory = (destination as NSString).deletingLastPathComponent
            let command = "mkdir -p \(Quote.shell(directory)); /bin/cp \(Quote.shell(record.backupPath)) \(Quote.shell(destination)); /usr/sbin/chown root:wheel \(Quote.shell(destination)); /bin/chmod 644 \(Quote.shell(destination))"
            let result = await Privileged.run(command, prompt: L("CleanOurMac 需要管理员权限来恢复系统后台服务配置。"))
            guard result.ok else {
                return (false, result.output.isEmpty ? L("恢复失败") : result.output)
            }
        } else {
            do {
                let destURL = URL(fileURLWithPath: destination)
                try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(atPath: record.backupPath, toPath: destination)
            } catch {
                return (false, error.localizedDescription)
            }
        }
        remove(record)
        return (true, nil)
    }

    private static func loadUnlocked() -> [LoginItemBackup] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([LoginItemBackup].self, from: data)) ?? []
    }

    private static func saveUnlocked(_ list: [LoginItemBackup]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(list) else { return }
        try? FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try? data.write(to: indexURL, options: .atomic)
    }
}

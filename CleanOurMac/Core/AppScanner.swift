import Foundation
import AppKit
import CoreServices

struct InstalledApp: Identifiable, Hashable {
    let url: URL
    let name: String
    let bundleID: String
    let version: String
    let modified: Date?
    var size: Int64
    /// 安装时间（取 bundle 创建时间，作为“安装于”展示；缺失时回退到修改时间）
    var installed: Date? = nil
    /// 最近使用时间（Spotlight 元数据，缺失时为 nil）
    var lastUsed: Date? = nil

    var id: String { url.path }

    /// 浏览器生成的网页应用（Quark / Chrome 等 Apps.localized 目录）
    var isWebApp: Bool {
        url.path.contains("/Apps.localized/")
            || bundleID.range(of: #"\.app\.[a-z]{32}$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func == (lhs: InstalledApp, rhs: InstalledApp) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum AppScanner {
    private static var searchRoots: [URL] {
        var roots = [URL(fileURLWithPath: "/Applications")]
        let home = URL(fileURLWithPath: NSHomeDirectory())
        roots.append(home.appendingPathComponent("Applications"))
        return roots
    }

    /// 按 bundle id 匹配的残留位置
    private static let idLeftoverTemplates: [String] = [
        "~/Library/Caches/{key}*",
        "~/Library/Caches/SentryCrash/{key}*",
        "~/Library/Preferences/{key}*",
        "~/Library/Preferences/ByHost/{key}*",
        "~/Library/Application Support/{key}*",
        "~/Library/Application Support/Caches/{key}*",
        "~/Library/Application Support/CrashReporter/{key}*",
        "~/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/{key}*",
        "~/Library/Application Scripts/*{key}*",
        "~/Library/Logs/{key}*",
        "~/Library/Logs/DiagnosticReports/{key}*",
        "~/Library/Containers/{key}*",
        "~/Library/Group Containers/*{key}*",
        "~/Library/Saved Application State/{key}*",
        "~/Library/HTTPStorages/{key}*",
        "~/Library/WebKit/{key}*",
        "~/Library/Cookies/{key}*",
        "~/Library/Internet Plug-Ins/{key}*",
        "~/Library/PreferencePanes/{key}*",
        "~/Library/QuickLook/{key}*",
        "~/Library/Screen Savers/{key}*",
        "~/Library/Services/{key}*",
        "~/Library/LaunchAgents/{key}*",
        "/Library/Caches/{key}*",
        "/Library/Preferences/{key}*",
        "/Library/Application Support/{key}*",
        "/Library/Application Support/CrashReporter/{key}*",
        "/Library/Logs/{key}*",
        "/Library/Logs/DiagnosticReports/{key}*",
        "/Library/Internet Plug-Ins/{key}*",
        "/Library/PreferencePanes/{key}*",
        "/Library/QuickLook/{key}*",
        "/Library/Screen Savers/{key}*",
        "/Library/Services/{key}*",
        "/Library/Extensions/{key}*",
        "/Library/LaunchAgents/{key}*",
        "/Library/LaunchDaemons/{key}*",
        "/Library/PrivilegedHelperTools/{key}*",
        "/private/var/db/receipts/{key}*"
    ]

    /// 按应用名称匹配的残留位置（仅精确同名，避免误删其他应用的数据）
    private static let nameLeftoverTemplates: [String] = [
        "~/Library/Caches/{key}",
        "~/Library/Logs/{key}",
        "~/Library/Logs/DiagnosticReports/{key}*",
        "~/Library/Application Support/{key}",
        "~/Library/Application Support/Caches/{key}",
        "~/Library/Preferences/{key}.plist",
        "~/Library/Caches/SentryCrash/{key}",
        "~/Library/Internet Plug-Ins/{key}",
        "~/Library/PreferencePanes/{key}",
        "~/Library/QuickLook/{key}",
        "~/Library/Screen Savers/{key}",
        "~/Library/Services/{key}",
        "/Library/Caches/{key}",
        "/Library/Application Support/{key}",
        "/Library/Logs/DiagnosticReports/{key}*",
        "/Library/Internet Plug-Ins/{key}",
        "/Library/PreferencePanes/{key}",
        "/Library/QuickLook/{key}",
        "/Library/Screen Savers/{key}",
        "/Library/Services/{key}",
        "/private/var/db/receipts/{key}*"
    ]

    /// 通过签名 Team + bundle id 后半段命中的组容器 / 应用脚本（如 88L2Q4487U.WeWorkMac）
    private static let teamLeftoverTemplates: [String] = [
        "~/Library/Group Containers/*{key}*",
        "~/Library/Application Scripts/*{key}*"
    ]

    /// 通过 entitlements 里的 App Group 命中的共享容器
    private static let groupLeftoverTemplates: [String] = [
        "~/Library/Group Containers/*{key}*",
        "~/Library/Application Scripts/*{key}*"
    ]

    /// Application Support 下 vendor 目录里的应用专属子项
    private static let vendorLeftoverTemplates: [String] = [
        "~/Library/Application Support/{vendor}/{name}*",
        "/Library/Application Support/{vendor}/{name}*"
    ]

    /// 枚举已安装应用（不含系统应用）
    static func installedApps() -> [InstalledApp] {
        var apps: [InstalledApp] = []
        var seen: Set<String> = []

        for root in searchRoots {
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles],
                errorHandler: { _, _ in true }
            ) else { continue }

            while let url = enumerator.nextObject() as? URL {
                guard url.pathExtension == "app" else { continue }
                enumerator.skipDescendants()
                guard !seen.contains(url.path) else { continue }
                seen.insert(url.path)
                if let app = readApp(url) { apps.append(app) }
            }
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// 读取单个 .app 的元信息（也用于从废纸篓里识别刚被移除的应用）
    static func readApp(_ url: URL) -> InstalledApp? {
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        // 只保留有 bundle id 的应用，避免误伤绿色软件
        guard let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { return nil }

        let name = localizedName(for: url)
            ?? (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let version = (plist["CFBundleShortVersionString"] as? String)
            ?? (plist["CFBundleVersion"] as? String)
            ?? "—"
        let dateValues = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        let modified = dateValues?.contentModificationDate
        let installed = dateValues?.creationDate ?? modified
        let lastUsed = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL).flatMap {
            MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date
        }

        return InstalledApp(url: url, name: name, bundleID: bundleID,
                            version: version, modified: modified, size: 0, installed: installed,
                            lastUsed: lastUsed)
    }

    /// 应用的真实显示名通常只写在 xx.lproj/InfoPlist.strings 里（如 WeChat.app 在中文下叫「微信」），
    /// 直接读 Info.plist 拿到的是英文基础名，这里按系统语言偏好解析本地化名称
    private static func localizedName(for url: URL) -> String? {
        guard let bundle = Bundle(url: url) else { return nil }
        let available = bundle.localizations.filter { $0 != "Base" }
        guard !available.isEmpty else { return nil }

        var prefs = Locale.preferredLanguages
        if !prefs.contains(where: { $0.hasPrefix("zh") }) {
            prefs.append(contentsOf: ["zh-Hans", "zh_CN"])
        }
        let candidates = Bundle.preferredLocalizations(from: available, forPreferences: prefs)
            + ["zh-Hans", "zh_CN", "zh-Hant", "zh_TW", "en"]
        for language in candidates {
            guard let path = bundle.path(forResource: "InfoPlist", ofType: "strings",
                                         inDirectory: nil, forLocalization: language),
                  let dict = NSDictionary(contentsOfFile: path) else { continue }
            if let display = dict["CFBundleDisplayName"] as? String, !display.isEmpty { return display }
            if let name = dict["CFBundleName"] as? String, !name.isEmpty { return name }
        }
        return nil
    }

    /// 应用本体体积（.app 是包，但我们要算内部真实体积）
    static func size(of url: URL) -> Int64 {
        var total: Int64 = 0
        let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey,
                                         .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey],
            options: [],
            errorHandler: { _, _ in true }
        )
        while let child = enumerator?.nextObject() as? URL {
            guard let v = try? child.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey,
                                                              .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]) else { continue }
            if v.isRegularFile == true, v.isSymbolicLink != true {
                total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? v.fileSize ?? 0)
            }
        }
        return total
    }

    /// 应用本体与内置辅助组件（登录项、XPC 服务、Helper）的 bundle id 与名称
    static func components(of app: InstalledApp) -> [(id: String, name: String)] {
        var result: [(id: String, name: String)] = [(app.bundleID, app.name)]
        var seen: Set<String> = [app.bundleID]

        let helperDirectories = [
            "Contents/Library/LoginItems",
            "Contents/XPCServices",
            "Contents/Helpers",
            "Contents/PlugIns",
            "Contents/Library/LaunchServices",
            "Contents/Library/SystemExtensions"
        ]
        for directory in helperDirectories {
            let base = app.url.appendingPathComponent(directory, isDirectory: true)
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }

            for child in children where ["app", "xpc", "appex", "systemextension"].contains(child.pathExtension) {
                let infoURL = child.appendingPathComponent("Contents/Info.plist")
                guard let data = try? Data(contentsOf: infoURL),
                      let plist = try? PropertyListSerialization.propertyList(
                          from: data, format: nil
                      ) as? [String: Any],
                      let id = plist["CFBundleIdentifier"] as? String, !id.isEmpty,
                      seen.insert(id).inserted else { continue }
                let name = (plist["CFBundleDisplayName"] as? String)
                    ?? (plist["CFBundleName"] as? String)
                    ?? child.deletingPathExtension().lastPathComponent
                result.append((id, name))
            }
        }
        return result
    }

    private static func sanitized(_ value: String) -> String {
        value.components(separatedBy: CharacterSet(charactersIn: "*?[]/")).joined()
    }

    /// 找出应用的残留文件
    static func leftovers(for app: InstalledApp) -> [ScanEntry] {
        var results: [ScanEntry] = []
        var seen: Set<String> = []
        let components = components(of: app)
        let signing = AppIdentity.signingInfo(for: app.url)
        let vendor = AppIdentity.vendor(from: app.bundleID)

        func collectURL(_ url: URL) {
            guard seen.insert(url.path).inserted else { return }
            let info = FS.info(of: url)
            results.append(ScanEntry(url: url, size: info.size,
                                     modified: info.modified, isDirectory: info.isDirectory))
        }

        func collectPath(_ path: String) {
            for url in FS.resolve(path) where !seen.contains(url.path) {
                collectURL(url)
            }
        }

        func collect(templates: [String], key: String) {
            guard !key.isEmpty else { return }
            for template in templates {
                collectPath(template.replacingOccurrences(of: "{key}", with: key))
            }
        }

        for component in components {
            let id = sanitized(component.id)
            if !id.isEmpty {
                collect(templates: idLeftoverTemplates, key: id)
                if let team = signing.teamID,
                   let last = component.id.split(separator: ".").last,
                   !last.isEmpty {
                    collect(templates: teamLeftoverTemplates, key: sanitized("\(team).\(last)"))
                }
            }

            var names = Set([component.name, AppIdentity.strippingTrailingDigits(component.name)])
            names = names.filter { !$0.isEmpty }
            for name in names {
                collect(templates: nameLeftoverTemplates, key: sanitized(name))
                if let vendor {
                    for template in vendorLeftoverTemplates {
                        let path = template
                            .replacingOccurrences(of: "{vendor}", with: sanitized(vendor))
                            .replacingOccurrences(of: "{name}", with: sanitized(name))
                        collectPath(path)
                    }
                }
            }
        }

        for group in signing.groupIDs {
            collect(templates: groupLeftoverTemplates, key: sanitized(group))
        }

        // 额外扫描 LaunchAgents / LaunchDaemons：文件名或 Label 与 bundle id 不一致时，
        // 通过 plist 内的程序路径是否指向应用本体来识别启动项
        for url in launchdPlists(for: app, components: components) {
            collectURL(url)
        }

        // 目录级兜底匹配：捕获应用扩展（.appex）容器、带团队前缀的组容器、
        // 以及名称与 bundle id 前缀不一致的衍生数据目录，尽量与已卸载残留扫描保持一致
        let identityIDs = Set([app.bundleID] + components.map(\.id))
            .map { $0.lowercased() }
            .filter { $0.count >= 5 && $0.contains(".") }
        for directory in identitySearchDirectories {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: directory), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }
            for url in entries {
                let normalized = normalizedEntryName(url.lastPathComponent)
                guard !normalized.isEmpty else { continue }
                let matched = identityIDs.contains { id in
                    normalized == id || normalized.hasPrefix(id + ".")
                }
                if matched {
                    collectURL(url)
                }
            }
        }

        return results.sorted { $0.size > $1.size }
    }

    private static var identitySearchDirectories: [String] {
        let home = NSHomeDirectory()
        return [
            home + "/Library/Caches",
            home + "/Library/Preferences",
            home + "/Library/Preferences/ByHost",
            home + "/Library/Application Support",
            home + "/Library/Application Scripts",
            home + "/Library/Logs",
            home + "/Library/Containers",
            home + "/Library/Group Containers",
            home + "/Library/Saved Application State",
            home + "/Library/HTTPStorages",
            home + "/Library/WebKit",
            home + "/Library/Cookies",
            home + "/Library/LaunchAgents",
            "/Library/Caches",
            "/Library/Preferences",
            "/Library/Application Support",
            "/Library/Logs",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
            "/Library/PrivilegedHelperTools"
        ]
    }

    private static func normalizedEntryName(_ name: String) -> String {
        var key = name
        for suffix in [".plist", ".savedState"] where key.hasSuffix(suffix) {
            key = String(key.dropLast(suffix.count))
        }
        key = key.replacingOccurrences(
            of: #"\.[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"#,
            with: "", options: .regularExpression
        )
        if key.lowercased().hasPrefix("group.") {
            key = String(key.dropFirst(6))
        }
        return AppIdentity.splitTeamPrefix(key).key.lowercased()
    }

    /// 查找属于该应用的 LaunchAgents / LaunchDaemons plist
    private static func launchdPlists(for app: InstalledApp,
                                      components: [(id: String, name: String)]) -> [URL] {
        let home = NSHomeDirectory()
        let directories = [
            home + "/Library/LaunchAgents",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons"
        ]
        let bundlePath = app.url.standardizedFileURL.path
        let ids = Set([app.bundleID] + components.map(\.id)).map { $0.lowercased() }.filter { !$0.isEmpty }
        let names = Set([app.name, AppIdentity.strippingTrailingDigits(app.name)]
                        + components.map(\.name)).map { $0.lowercased() }.filter { !$0.isEmpty }

        var matches: [URL] = []
        for directory in directories {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: directory), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }

            for url in files where url.pathExtension == "plist" {
                guard let data = try? Data(contentsOf: url),
                      let plist = try? PropertyListSerialization.propertyList(
                          from: data, format: nil
                      ) as? [String: Any] else { continue }

                let filename = url.deletingPathExtension().lastPathComponent.lowercased()
                let label = ((plist["Label"] as? String) ?? filename).lowercased()
                let program = (plist["Program"] as? String)
                    ?? (plist["ProgramArguments"] as? [String])?.first
                    ?? ""
                let programInBundle = !program.isEmpty
                    && (program == bundlePath || program.hasPrefix(bundlePath + "/"))

                func matchesToken(_ token: String, allowContain: Bool) -> Bool {
                    func match(_ value: String) -> Bool {
                        value == token || value.hasPrefix(token + ".")
                            || (allowContain && value.contains("." + token + "."))
                    }
                    return match(label) || match(filename)
                }
                // bundle id 足够具体，允许中间段匹配；应用显示名只做精确/前缀匹配，避免短名误伤其它服务
                let labelMatches = ids.contains { matchesToken($0, allowContain: true) }
                    || names.contains { matchesToken($0, allowContain: false) }
                if programInBundle || labelMatches {
                    matches.append(url)
                }
            }
        }
        return matches
    }

    /// 与其它已安装应用共用的组容器 / 脚本目录，默认不勾选
    static func sharedLeftoverIDs(for app: InstalledApp,
                                  leftovers: [ScanEntry],
                                  installed: [InstalledApp]? = nil) -> Set<String> {
        guard !leftovers.isEmpty else { return [] }
        let all = installed ?? installedApps()
        var otherGroups = Set<String>()
        var otherIDs = Set<String>()
        for other in all where other.id != app.id {
            for group in AppIdentity.signingInfo(for: other.url).groupIDs {
                otherGroups.insert(group.lowercased())
            }
            for component in components(of: other) {
                otherIDs.insert(component.id.lowercased())
            }
        }

        var shared = Set<String>()
        for entry in leftovers {
            let path = entry.url.path
            let inSharedLocation = path.contains("/Group Containers/")
                || path.contains("/Application Scripts/")
                || path.contains("/Containers/")
            guard inSharedLocation else { continue }
            let name = entry.url.lastPathComponent.lowercased()
            if otherGroups.contains(where: { !$0.isEmpty && name.contains($0) })
                || otherIDs.contains(where: { $0.contains(".") && name.contains($0) }) {
                shared.insert(entry.id)
            }
        }
        return shared
    }
}

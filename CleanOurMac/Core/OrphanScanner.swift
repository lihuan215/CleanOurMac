import Foundation
import AppKit

/// 找不到对应已安装应用的疑似残留
struct OrphanResidue: Identifiable, Hashable {
    enum Reason: String {
        case bundleID
        case teamID
        case nameOnly
        case service
    }

    let url: URL
    let size: Int64
    let modified: Date?
    let isDirectory: Bool
    /// 匹配依据：bundle id、签名 Team、服务标签或目录名称
    let key: String
    let reason: Reason
    /// 位于 /Library 等需要管理员权限删除的位置
    let requiresAdmin: Bool

    var id: String { url.path }
    var nameInferred: Bool { reason == .nameOnly }

    var displayPath: String {
        let home = NSHomeDirectory()
        return url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
    }

    var entry: ScanEntry {
        ScanEntry(url: url, size: size, modified: modified, isDirectory: isDirectory)
    }
}

/// 按 key 聚合后的残留组
struct OrphanGroup: Identifiable {
    let key: String
    let residues: [OrphanResidue]

    var id: String { key.lowercased() }
    var totalSize: Int64 { residues.reduce(0) { $0 + $1.size } }
}

/// 扫描应用已卸载但数据仍留在 Library 里的残留
enum OrphanScanner {

    // MARK: - 入口

    static func scan() -> [OrphanResidue] {
        let installed = InstalledIndex()
        var results: [OrphanResidue] = []
        var seen = Set<String>()

        func append(_ url: URL, parsed: ParsedKey, reason: OrphanResidue.Reason,
                    info: (size: Int64, modified: Date?, isDirectory: Bool)? = nil,
                    allowEmpty: Bool = false) {
            guard seen.insert(url.path).inserted else { return }
            let info = info ?? FS.info(of: url)
            guard info.size > 0 || allowEmpty else { return }
            results.append(OrphanResidue(
                url: url,
                size: info.size,
                modified: info.modified,
                isDirectory: info.isDirectory,
                key: parsed.key,
                reason: reason,
                requiresAdmin: requiresAdmin(url)
            ))
        }

        // 1. 按 bundle id / 签名 Team 扫描应用数据位置
        for location in bundleLocations {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: location.url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }

            for url in entries {
                let name = url.lastPathComponent
                if location.isPlist && !name.hasSuffix(".plist") { continue }
                if location.programAware, let program = launchProgram(of: url),
                   FileManager.default.fileExists(atPath: program) {
                    // 服务指向的程序仍然存在，说明还在使用
                    continue
                }

                let parsed = parseKey(name)
                guard isCandidate(parsed, location: location), !shouldIgnore(parsed.key) else { continue }
                if installed.matches(parsed) { continue }
                if !parsed.key.contains(".") || NSWorkspace.shared.urlForApplication(withBundleIdentifier: parsed.key) == nil {
                    let reason: OrphanResidue.Reason
                    if parsed.teamID != nil {
                        reason = .teamID
                    } else if location.programAware || location.url.path.contains("PrivilegedHelperTools") {
                        reason = .service
                    } else {
                        reason = .bundleID
                    }
                    // 空目录只针对带团队前缀的容器/应用脚本，避免误伤仍有用的空壳数据
                    let allowEmpty = parsed.teamID != nil
                    append(url, parsed: parsed, reason: reason, allowEmpty: allowEmpty)
                }
            }
        }

        // 2. 按目录名称推测（历史版本或不用 bundle id 命名的数据目录）
        for location in nameLocations {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: location.url, includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in entries {
                let name = url.lastPathComponent
                guard !name.hasPrefix("."), !name.hasPrefix("@"), !name.contains(".") else { continue }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
                      isDir.boolValue else { continue }

                let lower = name.lowercased()
                if ignoredNames.contains(lower) { continue }
                if installed.matchesName(name) { continue }
                if let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                   Date().timeIntervalSince(modified) < nameMinAge {
                    continue
                }
                let info = FS.info(of: url)
                guard info.size >= location.minSize else { continue }
                append(url, parsed: ParsedKey(raw: name, key: name, teamID: nil, grouped: false),
                       reason: .nameOnly, info: info)
            }
        }

        return results.sorted { $0.size > $1.size }
    }

    static func group(_ residues: [OrphanResidue]) -> [OrphanGroup] {
        let grouped = Dictionary(grouping: residues) { $0.key.lowercased() }
        return grouped.map { lowerKey, list in
            OrphanGroup(
                key: list.first?.key ?? lowerKey,
                residues: list.sorted { $0.size > $1.size }
            )
        }
        .sorted { $0.totalSize > $1.totalSize }
    }

    // MARK: - 扫描位置

    private struct Location {
        let url: URL
        var isPlist = false
        var programAware = false
    }

    private static var bundleLocations: [Location] {
        let home = NSHomeDirectory()
        return [
            Location(url: URL(fileURLWithPath: home + "/Library/Caches")),
            Location(url: URL(fileURLWithPath: home + "/Library/Caches/SentryCrash")),
            Location(url: URL(fileURLWithPath: home + "/Library/Preferences"), isPlist: true),
            Location(url: URL(fileURLWithPath: home + "/Library/Preferences/ByHost"), isPlist: true),
            Location(url: URL(fileURLWithPath: home + "/Library/Application Support")),
            Location(url: URL(fileURLWithPath: home + "/Library/Application Support/Caches")),
            Location(url: URL(fileURLWithPath: home + "/Library/Application Scripts")),
            Location(url: URL(fileURLWithPath: home + "/Library/Logs")),
            Location(url: URL(fileURLWithPath: home + "/Library/Logs/DiagnosticReports")),
            Location(url: URL(fileURLWithPath: home + "/Library/Containers")),
            Location(url: URL(fileURLWithPath: home + "/Library/Group Containers")),
            Location(url: URL(fileURLWithPath: home + "/Library/Saved Application State")),
            Location(url: URL(fileURLWithPath: home + "/Library/HTTPStorages")),
            Location(url: URL(fileURLWithPath: home + "/Library/WebKit")),
            Location(url: URL(fileURLWithPath: home + "/Library/Cookies")),
            Location(url: URL(fileURLWithPath: home + "/Library/Internet Plug-Ins")),
            Location(url: URL(fileURLWithPath: home + "/Library/PreferencePanes")),
            Location(url: URL(fileURLWithPath: home + "/Library/QuickLook")),
            Location(url: URL(fileURLWithPath: home + "/Library/Screen Savers")),
            Location(url: URL(fileURLWithPath: home + "/Library/Services")),
            Location(url: URL(fileURLWithPath: home + "/Library/LaunchAgents"), isPlist: true, programAware: true),
            Location(url: URL(fileURLWithPath: "/Library/Caches")),
            Location(url: URL(fileURLWithPath: "/Library/Preferences"), isPlist: true),
            Location(url: URL(fileURLWithPath: "/Library/Application Support")),
            Location(url: URL(fileURLWithPath: "/Library/Logs")),
            Location(url: URL(fileURLWithPath: "/Library/Logs/DiagnosticReports")),
            Location(url: URL(fileURLWithPath: "/Library/Internet Plug-Ins")),
            Location(url: URL(fileURLWithPath: "/Library/PreferencePanes")),
            Location(url: URL(fileURLWithPath: "/Library/QuickLook")),
            Location(url: URL(fileURLWithPath: "/Library/Screen Savers")),
            Location(url: URL(fileURLWithPath: "/Library/Services")),
            Location(url: URL(fileURLWithPath: "/Library/Extensions")),
            Location(url: URL(fileURLWithPath: "/Library/LaunchAgents"), isPlist: true, programAware: true),
            Location(url: URL(fileURLWithPath: "/Library/LaunchDaemons"), isPlist: true, programAware: true),
            Location(url: URL(fileURLWithPath: "/Library/PrivilegedHelperTools"))
        ]
    }

    private struct NameLocation {
        let url: URL
        let minSize: Int64
    }

    private static var nameLocations: [NameLocation] {
        let home = NSHomeDirectory()
        let mb: Int64 = 1024 * 1024
        return [
            NameLocation(url: URL(fileURLWithPath: home + "/Library/Application Support"), minSize: 5 * mb),
            NameLocation(url: URL(fileURLWithPath: home + "/Library/Caches"), minSize: 5 * mb),
            // 日志目录里常见的应用残留体积很小，单独放低门槛
            NameLocation(url: URL(fileURLWithPath: home + "/Library/Logs"), minSize: 256 * 1024),
            NameLocation(url: URL(fileURLWithPath: "/Library/Application Support"), minSize: 5 * mb)
        ]
    }

    // MARK: - 规则

    private static let reverseDNSPrefixes: Set<String> = [
        "com", "org", "net", "io", "cn", "dev", "app", "me", "co", "tv", "ai", "xyz",
        "edu", "gov", "mil", "uk", "de", "jp", "fr", "ru", "kr", "in", "it", "es",
        "nl", "se", "ch", "ca", "au", "br", "hk", "tw", "us", "eu", "gg", "sh", "so",
        "to", "cc", "fm", "gs", "im", "is", "info", "biz", "pro"
    ]

    /// Apple 系统组件、开发工具等不属于“已卸载应用”的固定数据
    private static let ignoredPrefixes: [String] = [
        "com.apple.",
        "group.com.apple.",
        "systemgroup.com.apple.",
        "com.cleanourmac",
        "com.google.",
        "org.cups.",
        "com.oracle.",
        "group.is.workflow.",
        "is.workflow."
    ]

    private static let ignoredExact: Set<String> = [
        "org.swift.swiftpm",
        "io.sentry",
        "org.graalvm.polyglot",
        "org.python.python",
        "org.chromium.chromium",
        "io.github.skylot.jadx",
        "com.android.emulator",
        "org.sparkle-project.sparkle.autoupdate",
        "com.onevcat.kingfisher.imagecache.default",
        "com.google.keystone.agent",
        "com.google.keystone.xpcservice",
        "com.google.googleupdater",
        "com.google.googleupdater.wake"
    ]

    /// 银行 U 盾等驱动组件仍在使用，避免误报
    private static let ignoredTokens: [String] = [
        "wdccb", "tendyron", "watchdata", "excelsecu", "esccb", "ccb_hdzb", ".ccb."
    ]

    /// 不以 bundle id 命名的公共/开发工具目录，避免名称推测误报
    private static let ignoredNames: Set<String> = [
        "homebrew", "pip", "ms-playwright", "pnpm", "npm", "yarn", "bun", "go-build",
        "node-gyp", "typescript", "electron", "flutter_engine", "swift-frontend",
        "libreoffice-kit", "geoservices", "passkit", "askpermission", "askpermissiond",
        "crashreporter", "coresimulator", "diagnosticreports", "appanalytics",
        "cleanourmac", "clouddocs", "callhistorydb", "callhistorytransactions",
        "categories", "knowledge", "mobilesync", "music", "facetime", "differentialprivacy",
        "animoji", "addressbook", "fileprovider", "icloud", "locationaccessstored",
        "networkserviceproxy", "google", "apple", "microsoft", "sentrycrash",
        "sparkle_generate_appcast", "cocoapods", "gradle", "maven", "dart", "kotlin",
        "go", "rust", "cargo", "uv", "pipx", "poetry", "virtualenv", "android", "sdk",
        "jdk", "jetbrains", "vscode", "cursor", "windsurf", "zed", "docker", "orbstack",
        "lima", "colima", "playwright", "puppeteer", "chromium", "torch", "conda",
        "miniconda", "anaconda", "pyenv", "nvm", "rbenv", "gvm", "sdkman", "tendyron",
        "ccb_hdzb_ukey", "watchdata", "excelsecu", "assistant", "baseband", "finder",
        "sync", "xcode", "privacypreservingmeasurement", "sirittsservice",
        "libcachedimagedata", "runtime-info-darwin-arm64-8a6218a8cfc7c563",
        "chrome_crashpad_handler", "ocrbin", "promotedcontentagent"
    ]

    /// 名称推测只针对长期未改动的目录，尽量降低误报
    private static let nameMinAge: TimeInterval = 60 * 24 * 3600

    private static func shouldIgnore(_ key: String) -> Bool {
        let lower = key.lowercased()
        if ignoredExact.contains(lower) { return true }
        if ignoredPrefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        return ignoredTokens.contains(where: { lower.contains($0) })
    }

    private static func requiresAdmin(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.hasPrefix("/Library/") || path.hasPrefix("/private/var/db/receipts/")
    }

    // MARK: - 路径解析

    private struct ParsedKey {
        let raw: String
        let key: String
        let teamID: String?
        let grouped: Bool
    }

    private static func parseKey(_ name: String) -> ParsedKey {
        var key = name
        for suffix in [".plist", ".savedState", ".bom", ".pkg"] where key.hasSuffix(suffix) {
            key = String(key.dropLast(suffix.count))
        }
        if key.hasSuffix(".plist") { key = String(key.dropLast(6)) }
        // ByHost 偏好文件末尾的硬件 UUID
        key = key.replacingOccurrences(
            of: #"\.[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"#,
            with: "", options: .regularExpression
        )

        var grouped = false
        if key.lowercased().hasPrefix("group.") {
            grouped = true
            key = String(key.dropFirst(6))
        }
        let split = AppIdentity.splitTeamPrefix(key)
        return ParsedKey(raw: name, key: split.key, teamID: split.teamID, grouped: grouped)
    }

    private static func isBundleIDLike(_ key: String) -> Bool {
        let parts = key.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        return reverseDNSPrefixes.contains(parts[0].lowercased())
    }

    private static func isCandidate(_ parsed: ParsedKey, location: Location) -> Bool {
        if parsed.teamID != nil {
            // 团队前缀容器：剩余部分可能是短名称（如 lv / feishu / WeWorkMac）
            return parsed.key.contains(".") ? isBundleIDLike(parsed.key) : parsed.key.count >= 2
        }
        if isBundleIDLike(parsed.key) { return true }
        if location.programAware {
            return parsed.key.contains(".")
        }
        return false
    }

    private static func launchProgram(of plistURL: URL) -> String? {
        guard plistURL.pathExtension == "plist",
              let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data, format: nil
              ) as? [String: Any] else { return nil }
        if let program = plist["Program"] as? String, !program.isEmpty { return program }
        return (plist["ProgramArguments"] as? [String])?.first
    }

    // MARK: - 已安装应用索引

    private struct InstalledIndex {
        let ids: Set<String>
        let names: Set<String>
        let teamIDs: Set<String>
        let groupIDs: Set<String>

        init() {
            var ids = Set<String>()
            var names = Set<String>()
            var teams = Set<String>()
            var groups = Set<String>()

            func addBundle(at url: URL, fallbackName: String? = nil) {
                let infoURL = url.appendingPathComponent("Contents/Info.plist")
                guard let data = try? Data(contentsOf: infoURL),
                      let plist = try? PropertyListSerialization.propertyList(
                          from: data, format: nil
                      ) as? [String: Any] else {
                    if let fallbackName { names.insert(fallbackName) }
                    return
                }
                if let id = plist["CFBundleIdentifier"] as? String, !id.isEmpty { ids.insert(id) }
                let name = (plist["CFBundleDisplayName"] as? String)
                    ?? (plist["CFBundleName"] as? String)
                    ?? fallbackName ?? url.deletingPathExtension().lastPathComponent
                names.insert(name)
                names.insert(AppIdentity.strippingTrailingDigits(name))
                let signing = AppIdentity.signingInfo(for: url)
                if let team = signing.teamID { teams.insert(team) }
                for group in signing.groupIDs { groups.insert(group) }
            }

            for app in AppScanner.installedApps() {
                ids.insert(app.bundleID)
                names.insert(app.name)
                names.insert(AppIdentity.strippingTrailingDigits(app.name))
                let signing = AppIdentity.signingInfo(for: app.url)
                if let team = signing.teamID { teams.insert(team) }
                for group in signing.groupIDs { groups.insert(group) }
                for component in AppScanner.components(of: app) {
                    ids.insert(component.id)
                    names.insert(component.name)
                    names.insert(AppIdentity.strippingTrailingDigits(component.name))
                }
            }

            // 输入法不在 /Applications 里，单独补充
            for root in ["/Library/Input Methods"] {
                guard let items = try? FileManager.default.contentsOfDirectory(
                    at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
                ) else { continue }
                for item in items where item.pathExtension == "app" {
                    addBundle(at: item, fallbackName: item.deletingPathExtension().lastPathComponent)
                }
            }

            // 正在运行的应用与辅助进程同样视为在用
            for running in NSWorkspace.shared.runningApplications {
                if let id = running.bundleIdentifier { ids.insert(id) }
                if let name = running.localizedName {
                    names.insert(name)
                    names.insert(AppIdentity.strippingTrailingDigits(name))
                }
            }

            // 已安装应用的 id 也可能带团队前缀，去掉后再参与匹配
            var normalizedIDs = Set<String>()
            for id in ids {
                normalizedIDs.insert(id.lowercased())
                normalizedIDs.insert(AppIdentity.splitTeamPrefix(id).key.lowercased())
                // 如 com.openai.codex → Codex，用于识别以应用名命名的数据目录
                if let last = id.split(separator: ".").last.map(String.init) {
                    let token = last.lowercased()
                    let generic: Set<String> = ["app", "mac", "desktop", "client", "helper",
                                                "pro", "lite", "shell", "core", "service", "agent"]
                    if token.count >= 3 && !generic.contains(token) {
                        names.insert(token)
                    }
                }
            }
            self.ids = normalizedIDs
            self.names = Set(names.map { $0.lowercased() })
            self.teamIDs = Set(teams.map { $0.lowercased() })
            var normalizedGroups = Set<String>()
            for group in groups {
                let lower = group.lowercased()
                normalizedGroups.insert(lower)
                normalizedGroups.insert(AppIdentity.splitTeamPrefix(lower).key.lowercased())
            }
            self.groupIDs = normalizedGroups
        }

        func matches(_ parsed: ParsedKey) -> Bool {
            // 团队前缀命中已安装应用的签名团队：视为仍在使用的共享容器
            if let team = parsed.teamID, teamIDs.contains(team.lowercased()) {
                return true
            }

            let lower = parsed.key.lowercased()
            var variants: Set<String> = [lower]
            if parsed.grouped { variants.insert("group." + lower) }

            for variant in variants {
                if ids.contains(variant) { return true }
                if groupIDs.contains(variant) { return true }
                if groupIDs.contains(where: { $0.contains(variant) || variant.contains($0) }) {
                    return true
                }
                for id in ids where id.count >= 5 && id.contains(".") {
                    if variant.hasPrefix(id + ".") || id.hasPrefix(variant + ".") || variant.contains(id) {
                        return true
                    }
                }
                // group.net.whatsapp.family 这类系统/共用组容器：vendor 命中已安装应用时跳过
                if parsed.grouped,
                   let vendor = variant.split(separator: ".").prefix(2).joined(separator: ".").nilIfEmpty,
                   ids.contains(where: { $0.hasPrefix(vendor + ".") }) {
                    return true
                }
            }
            return false
        }

        func matchesName(_ raw: String) -> Bool {
            let name = raw.lowercased()
            let stripped = AppIdentity.strippingTrailingDigits(raw).lowercased()
            if names.contains(name) || names.contains(stripped) { return true }
            for installed in names where installed.count >= 3 {
                if name.hasPrefix(installed + " ") || name.hasPrefix(installed + ".") {
                    return true
                }
            }
            return false
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

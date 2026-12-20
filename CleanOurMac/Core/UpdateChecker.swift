import Foundation
import CryptoKit
import AppKit
import ApplicationServices

/// 单个应用的更新检查结果
struct AppUpdate: Identifiable {
    let app: InstalledApp
    let status: Status
    /// App Store 上的应用标题，用来和 App Store「更新」页里的条目对应
    var storeName: String? = nil
    /// 更新说明（App Store releaseNotes 或 appcast 的 description / releaseNotesLink）
    var releaseNotes: String? = nil
    /// 更新包体积（App Store fileSizeBytes 或 appcast enclosure 的 length）
    var downloadSize: Int64? = nil

    var id: String { app.id }

    enum Status {
        case available(latest: String, url: URL?, signature: String?)
        case upToDate
        case unknown(reason: String)
    }

    var isAvailable: Bool {
        if case .available = status { return true }
        return false
    }

    var latestVersion: String? {
        if case let .available(latest, _, _) = status { return latest }
        return nil
    }

    var downloadURL: URL? {
        if case let .available(_, url, _) = status { return url }
        return nil
    }

    /// appcast 中的 Ed25519 签名（base64），用于校验下载到的更新包
    var downloadSignature: String? {
        if case let .available(_, _, signature) = status { return signature }
        return nil
    }

    var note: String? {
        if case let .unknown(reason) = status { return reason }
        return nil
    }
}

/// 应用更新检查
/// - App Store 应用：读取 Bundle 内的 _MASReceipt，再通过 iTunes Lookup 比较版本
/// - Sparkle 应用：读取 Info.plist 的 SUFeedURL，解析 appcast 取最新版本
/// - 其他分发方式：标记为无法检查，不臆测版本
enum UpdateChecker {
    static func check(
        apps: [InstalledApp],
        progress: @escaping (Int, Int) -> Void
    ) async -> [AppUpdate] {
        guard !apps.isEmpty else { return [] }
        let total = apps.count
        let recordedVersions = await appStoreRecordedVersions()
        var results: [AppUpdate?] = []

        await withTaskGroup(of: AppUpdate?.self) { group in
            var iterator = apps.makeIterator()
            let concurrency = 6
            for _ in 0..<concurrency {
                guard let app = iterator.next() else { break }
                group.addTask { await inspect(app, recordedVersions: recordedVersions) }
            }

            var completed = 0
            while let result = await group.next() {
                completed += 1
                results.append(result)
                let done = completed
                DispatchQueue.main.async { progress(done, total) }
                if let app = iterator.next() {
                    group.addTask { await inspect(app, recordedVersions: recordedVersions) }
                }
            }
        }

        return results.compactMap { $0 }.sorted { lhs, rhs in
            let leftRank = rank(lhs.status)
            let rightRank = rank(rhs.status)
            if leftRank == rightRank { return lhs.app.name.localizedStandardCompare(rhs.app.name) == .orderedAscending }
            return leftRank < rightRank
        }
    }

    private static func rank(_ status: AppUpdate.Status) -> Int {
        switch status {
        case .available: return 0
        case .upToDate: return 1
        case .unknown: return 2
        }
    }

    /// 更新完成后重新检查单个应用，用于刷新列表中的版本与可更新状态
    static func recheck(_ app: InstalledApp) async -> AppUpdate? {
        let recordedVersions = await appStoreRecordedVersions()
        return await inspect(app, recordedVersions: recordedVersions)
    }

    // MARK: - 检查单个应用

    private static func inspect(_ app: InstalledApp, recordedVersions: [String: String]) async -> AppUpdate? {
        guard !app.bundleID.isEmpty else {
            return AppUpdate(app: app, status: .unknown(reason: L("缺少 Bundle ID")))
        }

        if let feed = sparkleFeed(for: app) {
            guard let data = await fetch(feed) else {
                return AppUpdate(app: app, status: .unknown(reason: L("无法访问更新源")))
            }
            let parser = AppcastParser()
            let xml = XMLParser(data: data)
            xml.delegate = parser
            xml.parse()

            guard let newest = parser.newest else {
                return AppUpdate(app: app, status: .unknown(reason: L("更新源没有有效版本")))
            }
            if VersionCompare.isNewer(newest.version, than: app.version) {
                return AppUpdate(app: app, status: .available(
                    latest: newest.version, url: newest.url, signature: newest.signature
                ), releaseNotes: newest.releaseNotes, downloadSize: newest.size)
            }
            return AppUpdate(app: app, status: .upToDate)
        }

        if hasMASReceipt(app) {
            return await lookupAppStore(app, recordedVersion: recordedVersions[app.bundleID])
        }

        return AppUpdate(app: app, status: .unknown(reason: L("非 App Store / Sparkle 分发")))
    }

    private static func sparkleFeed(for app: InstalledApp) -> URL? {
        guard let bundle = Bundle(url: app.url),
              let raw = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: raw),
              url.scheme == "https" else {
            return nil
        }
        return url
    }

    private static func hasMASReceipt(_ app: InstalledApp) -> Bool {
        FileManager.default.fileExists(
            atPath: app.url.appendingPathComponent("Contents/_MASReceipt/receipt").path
        )
    }

    private static func lookupAppStore(_ app: InstalledApp, recordedVersion: String?) async -> AppUpdate {
        guard let encoded = app.bundleID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return AppUpdate(app: app, status: .unknown(reason: L("Bundle ID 无法查询")))
        }

        // Lookup 不指定 storefront 时会落到默认商店，中国区独占的应用会查不到结果；
        // 先按系统地区查，查不到再依次尝试常见商店
        for storefront in storefronts() {
            guard let url = URL(string: "https://itunes.apple.com/lookup?bundleId=\(encoded)&country=\(storefront)") else {
                continue
            }
            guard let data = await fetch(url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]],
                  let first = results.first,
                  let lookupLatest = first["version"] as? String else {
                continue
            }

            let trackURL = (first["trackViewUrl"] as? String).flatMap { URL(string: $0) }
            let storeName = first["trackName"] as? String
            // App Store 自己的记录比 Lookup 更准：Lookup 可能已返回灰度/分阶段发布的新版本，
            // 而商店实际还没给这台机器推送（典型表现是商店显示「打开」，这里却一直提示有更新）
            let latest = recordedVersion.flatMap { $0.isEmpty ? nil : $0 } ?? lookupLatest
            let releaseNotes = (first["releaseNotes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let downloadSize = (first["fileSizeBytes"] as? String).flatMap { Int64($0) }
            if VersionCompare.isNewer(latest, than: app.version) {
                return AppUpdate(app: app, status: .available(latest: latest, url: trackURL, signature: nil),
                                 storeName: storeName,
                                 releaseNotes: (releaseNotes?.isEmpty ?? true) ? nil : releaseNotes,
                                 downloadSize: downloadSize)
            }
            return AppUpdate(app: app, status: .upToDate, storeName: storeName,
                             releaseNotes: (releaseNotes?.isEmpty ?? true) ? nil : releaseNotes)
        }

        return AppUpdate(app: app, status: .unknown(reason: L("App Store 未返回版本信息")))
    }

    /// 读取 App Store 本地记录的「商店版本」，以商店实际推送为准
    private static func appStoreRecordedVersions() async -> [String: String] {
        let db = NSHomeDirectory() + "/Library/Caches/com.apple.appstoreagent/storeSystem.db"
        guard FileManager.default.fileExists(atPath: db) else { return [:] }
        let query = "select bundle_id, json_extract(metadata, '$.attributes.platformAttributes.osx.latestVersionInfo.versionDisplay'), timestamp from mapi_app_update where bundle_id is not null;"
        let result = await Shell.run("/usr/bin/sqlite3", ["-readonly", db, query])
        guard result.ok else { return [:] }
        var versions: [String: String] = [:]
        let now = Date().timeIntervalSinceReferenceDate
        for line in result.output.split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, !parts[1].isEmpty else { continue }
            // 只信任近期写入的记录，太旧的缓存交给 Lookup 判断
            if let timestamp = Double(parts[2]), now - timestamp > 7 * 24 * 3600 { continue }
            versions[String(parts[0])] = String(parts[1])
        }
        return versions
    }

    private static func storefronts() -> [String] {
        var list: [String] = []
        if let region = Locale.current.region?.identifier.lowercased(), !region.isEmpty {
            list.append(region)
        }
        for fallback in ["cn", "us"] where !list.contains(fallback) {
            list.append(fallback)
        }
        return list
    }

    private static func fetch(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("CleanOurMac/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        return data
    }
}

// MARK: - 更新包下载

/// Sparkle 的更新源通常直接给出 .dmg / .zip，可以下载到“下载”目录再打开；
/// App Store 的链接只是商店页面，仍然交给系统浏览器
enum UpdateDownloader {
    enum Result {
        /// 已下载并保存（若 appcast 带签名则已通过校验）
        case saved(URL)
        /// 签名校验未通过或无法校验，文件已删除
        case rejected(String)
        /// 网络或写盘失败
        case failed(String)
    }

    static func isDirectPackage(_ url: URL) -> Bool {
        ["dmg", "zip", "pkg", "mpkg"].contains(url.pathExtension.lowercased())
    }

    /// 读取目标应用 Info.plist 里的 SUPublicEDKey，作为校验更新包的信任根
    static func publicKey(of app: InstalledApp) -> String? {
        guard let bundle = Bundle(url: app.url),
              let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              !key.isEmpty else {
            return nil
        }
        return key
    }

    static func download(_ url: URL, signature: String, app: InstalledApp) async -> Result {
        // 只允许下载经过 Ed25519 签名校验的 HTTPS 直链
        guard url.scheme?.lowercased() == "https" else {
            return .rejected(L("更新包下载链接不是 HTTPS，已拒绝下载"))
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("CleanOurMac/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        guard let (temp, response) = try? await URLSession.shared.download(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return .failed(L("下载失败"))
        }

        // 校验不通过绝不落盘
        guard let key = publicKey(of: app) else {
            try? FileManager.default.removeItem(at: temp)
            return .rejected(L("{0} 的更新包带签名，但应用内缺少公钥，无法校验", [String(describing: (app.name))]))
        }
        guard verify(file: temp, signatureBase64: signature, publicKeyBase64: key) else {
            try? FileManager.default.removeItem(at: temp)
            return .rejected(L("{0} 的更新包签名校验未通过，已删除", [String(describing: (app.name))]))
        }

        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        var target = downloads.appendingPathComponent(
            safeFileName(url.lastPathComponent)
        )

        let base = target.deletingPathExtension().lastPathComponent
        let ext = target.pathExtension
        var index = 2
        while FileManager.default.fileExists(atPath: target.path) {
            let name = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            target = downloads.appendingPathComponent(name)
            index += 1
        }

        do {
            try FileManager.default.moveItem(at: temp, to: target)
            return .saved(target)
        } catch {
            return .failed(L("无法写入下载目录"))
        }
    }

    private static func safeFileName(_ raw: String) -> String {
        let invalid = raw.isEmpty || raw == "." || raw == ".." || raw.contains("/") || raw.unicodeScalars.contains(where: { $0.value < 0x20 })
        return invalid ? "CleanOurMac-Update" : raw
    }

    /// Sparkle 的 Ed25519 签名：对安装包原始字节做校验
    private static func verify(file: URL, signatureBase64: String, publicKeyBase64: String) -> Bool {
        guard let signature = Data(base64Encoded: signatureBase64),
              let keyData = Data(base64Encoded: publicKeyBase64),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let payload = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            return false
        }
        return publicKey.isValidSignature(signature, for: payload)
    }
}

// MARK: - App Store 自动更新

/// App Store 应用只能由系统 App Store 下载安装；这里在后台打开商店的「更新」页并借辅助功能触发更新，
/// 再持续读取商店界面里的进度，交给应用更新模块展示
enum AppStoreAutomation {
    enum Outcome {
        /// 已成功触发更新
        case clicked
        /// App Store 显示该应用已是最新（按钮为「打开」）
        case alreadyUpToDate
        /// 没找到对应应用的更新条目
        case notFound
        /// 未授予辅助功能权限
        case needsPermission
        case failed
    }

    struct DownloadStatus: Sendable {
        enum Phase: Sendable {
            case downloading(percent: Double)
            case starting
            case paused
            case waiting
            case notStarted
            /// 更新已完成，App Store 显示「打开」
            case installed
        }
        let phase: Phase
    }

    /// App Store 当前界面可读取的进度；canQuery 为 false 表示商店已退出或窗口关闭
    struct Snapshot: Sendable {
        let canQuery: Bool
        let rows: [String: DownloadStatus]
    }

    private static let bundleID = "com.apple.AppStore"
    private static let updatesPageURL = URL(string: "macappstore://showUpdatesPage")!

    /// 本次启动是否已经弹过辅助功能引导，避免每次点击更新都重复弹窗
    @MainActor
    private static var didPromptAccessibility = false

    /// 检查辅助功能权限；未授权时最多弹一次系统引导框
    @MainActor
    static func isAccessibilityTrusted() -> Bool {
        if AXIsProcessTrusted() { return true }
        guard !didPromptAccessibility else { return false }
        didPromptAccessibility = true
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        return false
    }

    /// 在后台后台触发指定应用更新（应用名按 App Store 标题匹配）
    @MainActor
    static func startUpdate(storeName: String?, fallbackName: String, timeout: TimeInterval = 20) async -> Outcome {
        // 点击其他应用的界面需要辅助功能授权；未授权时返回提示，不再打开 App Store
        guard isAccessibilityTrusted() else {
            return .needsPermission
        }

        // 隐藏打开 App Store 的更新页，不把商店窗口弹到前台
        await openHidden(updatesPageURL)

        let candidates = [storeName, fallbackName].compactMap { $0 }
        let deadline = Date().addingTimeInterval(timeout)

        // 等待目标应用出现在更新列表里
        while Date() < deadline {
            guard let app = runningApp() else {
                try? await Task.sleep(nanoseconds: 250_000_000)
                continue
            }
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            if let row = targetRow(names: candidates, in: axApp) {
                switch row.phase {
                case .downloading, .starting:
                    app.hide()
                    return .clicked
                case .installed:
                    app.hide()
                    return .alreadyUpToDate
                case .notStarted, .paused:
                    break
                case .waiting:
                    app.hide()
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                break
            }
            app.hide()
            try? await Task.sleep(nanoseconds: 300_000_000)
        }

        // 点击「更新 / 继续」并确认状态切换到下载中
        for attempt in 0..<3 {
            guard let app = runningApp() else { return .failed }
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            guard let row = targetRow(names: candidates, in: axApp) else {
                try? await Task.sleep(nanoseconds: 300_000_000)
                continue
            }
            if case .downloading = row.phase { app.hide(); return .clicked }
            if case .starting = row.phase { app.hide(); return .clicked }
            if case .installed = row.phase { app.hide(); return .alreadyUpToDate }
            guard let button = row.button else {
                try? await Task.sleep(nanoseconds: 300_000_000)
                continue
            }

            // 后台点击；App Store 响应点击时会自行置前，立即隐藏（不主动 activate，避免商店窗口弹到前台）
            _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
            app.hide()

            // 最多等 1 秒确认状态变化
            for _ in 0..<5 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if let current = runningApp() { current.hide() }
                if let updated = targetRow(names: candidates,
                                           in: AXUIElementCreateApplication(app.processIdentifier)) {
                    switch updated.phase {
                    case .downloading, .starting:
                        return .clicked
                    case .installed:
                        return .alreadyUpToDate
                    case .notStarted, .paused, .waiting:
                        continue
                    }
                }
                if attempt < 2, Date() < deadline { break }
            }
        }

        if let app = runningApp() { app.hide() }
        return .failed
    }

    /// 暂停正在下载的更新（点击 App Store 更新页上的圆形进度按钮）
    @MainActor
    static func pauseUpdate(storeName: String?, fallbackName: String, timeout: TimeInterval = 12) async -> Bool {
        guard isAccessibilityTrusted() else { return false }

        let candidates = [storeName, fallbackName].compactMap { $0 }
        let deadline = Date().addingTimeInterval(timeout)
        var navigated = false

        while Date() < deadline {
            guard let app = runningApp() else {
                if !navigated {
                    await openHidden(updatesPageURL)
                    navigated = true
                } else {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
                continue
            }
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            guard let row = targetRow(names: candidates, in: axApp) else {
                if !navigated {
                    await openHidden(updatesPageURL)
                    navigated = true
                } else {
                    app.hide()
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
                continue
            }

            switch row.phase {
            case .paused:
                app.hide()
                return true
            case .downloading:
                if let button = row.button {
                    _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
                    app.hide()
                    for _ in 0..<5 {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        if let current = runningApp() { current.hide() }
                        if let after = targetRow(names: candidates,
                                                 in: AXUIElementCreateApplication(app.processIdentifier)),
                           case .paused = after.phase {
                            return true
                        }
                    }
                }
            default:
                break
            }
            app.hide()
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        if let app = runningApp() { app.hide() }
        return false
    }

    /// 读取当前 App Store 界面里的更新进度（不启动、不切换页面）
    static func progressSnapshot() async -> Snapshot {
        await Task.detached(priority: .utility) {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
                return Snapshot(canQuery: false, rows: [:])
            }
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var windowsValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsValue) == .success,
                  let windows = windowsValue as? [AXUIElement], !windows.isEmpty else {
                return Snapshot(canQuery: false, rows: [:])
            }
            var result: [String: DownloadStatus] = [:]
            for row in rows(in: axApp) {
                result[normalizeName(row.name)] = DownloadStatus(phase: row.phase)
            }
            return Snapshot(canQuery: true, rows: result)
        }.value
    }

    /// 无法自动触发时把 App Store 更新页展示给用户手动操作
    @MainActor
    static func presentUpdatesPage() {
        NSWorkspace.shared.open(updatesPageURL)
    }

    static func normalizeName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "：", with: ":")
            .lowercased()
    }

    // MARK: - 读取 App Store 界面

    private struct RowInfo {
        let name: String
        let phase: DownloadStatus.Phase
        let button: AXUIElement?
    }

    private struct AXItem {
        let isButton: Bool
        let text: String
        let element: AXUIElement?
    }

    @MainActor
    private static func openHidden(_ url: URL) async {
        let previousFrontmost = NSWorkspace.shared.frontmostApplication
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            NSWorkspace.shared.open(url, configuration: config) { app, _ in
                app?.hide()
                continuation.resume()
            }
        }
        // 打开更新页后 App Store 仍可能自行置前：立即隐藏并把前台还给之前的应用
        if let app = runningApp() { app.hide() }
        if let previous = previousFrontmost, previous.bundleIdentifier != bundleID {
            previous.activate(options: [.activateAllWindows])
        }
    }

    private static func runningApp() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    /// 更新页每一行的顺序是：应用标题、日期、状态按钮（更新 / 继续 / 8.2%已加载…）
    private static func rows(in axApp: AXUIElement) -> [RowInfo] {
        var items: [AXItem] = []
        flatten(axApp, into: &items)

        var result: [RowInfo] = []
        for index in items.indices where items[index].isButton {
            guard let phase = parseStatus(items[index].text) else { continue }
            guard index >= 2, !items[index - 1].isButton, !items[index - 2].isButton else { continue }
            let name = items[index - 2].text
            result.append(RowInfo(name: name, phase: phase, button: items[index].element))
        }
        return result
    }

    private static func flatten(_ element: AXUIElement, depth: Int = 0, into items: inout [AXItem]) {
        guard depth <= 14 else { return }
        guard let role = stringAttribute(element, kAXRoleAttribute) else { return }

        if role == kAXButtonRole as String {
            let title = stringAttribute(element, kAXTitleAttribute) ?? ""
            let description = stringAttribute(element, kAXDescriptionAttribute) ?? ""
            let text = title.isEmpty ? description : title
            if !text.isEmpty {
                items.append(AXItem(isButton: true, text: text, element: element))
            }
            return
        }
        if role == kAXStaticTextRole as String {
            if let value = stringAttribute(element, kAXValueAttribute), !value.isEmpty {
                items.append(AXItem(isButton: false, text: value, element: nil))
            }
            return
        }

        var childrenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenValue) == .success,
              let children = childrenValue as? [AXUIElement] else { return }
        for child in children {
            flatten(child, depth: depth + 1, into: &items)
        }
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func targetRow(names: [String], in axApp: AXUIElement) -> RowInfo? {
        let allRows = rows(in: axApp)
        let targets = names.map(normalizeName).filter { !$0.isEmpty }
        if let exact = allRows.first(where: { targets.contains(normalizeName($0.name)) }) {
            return exact
        }
        // 仅在名字足够长时做前缀兜底，降低 "QQ" 之类短名误点其它应用更新的风险
        return allRows.first { row in
            let name = normalizeName(row.name)
            return targets.contains { target in
                target.count >= 3 && name.count >= 3
                    && (name.hasPrefix(target) || target.hasPrefix(name))
            }
        }
    }

    private static func parseStatus(_ text: String) -> DownloadStatus.Phase? {
        if let range = text.range(of: #"\d+(?:\.\d+)?%"#, options: .regularExpression),
           let percent = Double(text[range].dropLast()) {
            return .downloading(percent: percent)
        }
        switch text {
        case "正在加载", "Loading": return .starting
        case "等待中", "Waiting": return .waiting
        case "继续", "Resume": return .paused
        case "更新", "Update": return .notStarted
        case "打开", "Open": return .installed
        default: return nil
        }
    }
}

// MARK: - 版本号比较

enum VersionCompare {
    static func isNewer(_ lhs: String, than rhs: String) -> Bool {
        compare(lhs, rhs) == .orderedDescending
    }

    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = split(lhs)
        let right = split(rhs)
        let count = max(left.core.count, right.core.count)
        for index in 0..<count {
            let l = index < left.core.count ? left.core[index] : 0
            let r = index < right.core.count ? right.core[index] : 0
            if l != r { return l > r ? .orderedDescending : .orderedAscending }
        }
        // 核心数字相同：带预发布后缀（beta/rc/alpha 等）的版本早于正式版本
        let lSuffix = left.suffix.lowercased()
        let rSuffix = right.suffix.lowercased()
        if lSuffix.isEmpty && rSuffix.isEmpty { return .orderedSame }
        if lSuffix.isEmpty { return .orderedDescending }
        if rSuffix.isEmpty { return .orderedAscending }
        return compareSuffix(lSuffix, rSuffix)
    }

    /// 拆出数字核心与后缀：1.2.3-beta1 -> [1,2,3] + "beta1"
    private static func split(_ value: String) -> (core: [Int], suffix: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        var digits = ""
        var suffix = ""
        var inSuffix = false
        for character in trimmed {
            if !inSuffix {
                if character.isNumber {
                    digits.append(character)
                } else if character == "." {
                    digits.append(".")
                } else {
                    inSuffix = true
                    suffix.append(character)
                }
            } else {
                suffix.append(character)
            }
        }
        let core = digits
            .split(separator: ".")
            .map { Int($0) ?? 0 }
        return (core, suffix)
    }

    /// 按字母/数字片段比较预发布后缀
    private static func compareSuffix(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = tokens(lhs)
        let right = tokens(rhs)
        let count = max(left.count, right.count)
        for index in 0..<count {
            guard index < left.count, index < right.count else {
                return left.count > right.count ? .orderedDescending : .orderedAscending
            }
            let l = left[index]
            let r = right[index]
            let lNum = Int(l)
            let rNum = Int(r)
            if let lNum, let rNum {
                if lNum != rNum { return lNum > rNum ? .orderedDescending : .orderedAscending }
            } else if l != r {
                return l > r ? .orderedDescending : .orderedAscending
            }
        }
        return .orderedSame
    }

    private static func tokens(_ value: String) -> [String] {
        var result: [String] = []
        var current = ""
        var isNumberRun = false
        for character in value {
            let isNum = character.isNumber
            if current.isEmpty {
                current.append(character)
                isNumberRun = isNum
            } else if isNum == isNumberRun {
                current.append(character)
            } else {
                result.append(current)
                current = String(character)
                isNumberRun = isNum
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

// MARK: - appcast 解析

private final class AppcastParser: NSObject, XMLParserDelegate {
    struct Item {
        var version: String
        var url: URL?
        var signature: String?
        var channel: String?
        var minimumSystemVersion: String?
        var releaseNotes: String?
        var size: Int64?
    }

    private(set) var items: [Item] = []
    private var current: (version: String?, url: URL?, signature: String?,
                          channel: String?, minSystem: String?, text: String?,
                          notes: String?, notesLink: String?, size: Int64?)?

    var newest: Item? {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        let currentOS = "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"
        return items.filter { item in
            guard !item.version.isEmpty else { return false }
            // 跳过预发布频道，避免把 beta 版本当作正式更新
            if let channel = item.channel?.trimmingCharacters(in: .whitespaces), !channel.isEmpty { return false }
            if let minOS = item.minimumSystemVersion?.trimmingCharacters(in: .whitespaces), !minOS.isEmpty,
               VersionCompare.isNewer(minOS, than: currentOS) {
                return false
            }
            return true
        }.max {
            VersionCompare.compare($0.version, $1.version) == .orderedAscending
        }
    }

    private func normalizedElement(_ elementName: String) -> String {
        let lower = elementName.lowercased()
        if let colon = lower.lastIndex(of: ":") {
            return String(lower[lower.index(after: colon)...])
        }
        return lower
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = normalizedElement(elementName)
        if name == "item" {
            current = (nil, nil, nil, nil, nil, nil, nil, nil, nil)
            return
        }
        guard current != nil else { return }
        if name == "enclosure" {
            let version = attributeDict["sparkle:shortVersionString"]
                ?? attributeDict["sparkle:shortversionstring"]
                ?? attributeDict["sparkle:version"]
                ?? attributeDict["shortVersionString"]
                ?? attributeDict["shortversionstring"]
                ?? attributeDict["version"]
            if let version, !version.isEmpty {
                current?.version = version
            }
            if let raw = attributeDict["url"] {
                current?.url = URL(string: raw)
            }
            if let signature = attributeDict["sparkle:edSignature"]
                ?? attributeDict["edSignature"]
                ?? attributeDict["sparkle:edsignature"]
                ?? attributeDict["edsignature"],
               !signature.isEmpty {
                current?.signature = signature
            }
            if let raw = attributeDict["length"], let size = Int64(raw) {
                current?.size = size
            }
            return
        }
        // item 级子元素：sparkle:shortVersionString / sparkle:version / sparkle:channel / sparkle:minimumSystemVersion
        current?.text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard current != nil, current?.text != nil else { return }
        current?.text? += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = normalizedElement(elementName)
        if name == "item" {
            if let current, let version = current.version {
                let notes = current.notes ?? current.notesLink
                items.append(Item(version: version, url: current.url, signature: current.signature,
                                  channel: current.channel, minimumSystemVersion: current.minSystem,
                                  releaseNotes: notes, size: current.size))
            }
            current = nil
            return
        }
        guard current != nil, let text = current?.text?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return
        }
        switch name {
        case "shortversionstring":
            if !text.isEmpty { current?.version = text }
        case "version":
            // enclosure 上的 shortVersionString / version 属性优先于 item 子元素文本
            if (current?.version?.isEmpty ?? true), !text.isEmpty {
                current?.version = text
            }
        case "channel":
            current?.channel = text
        case "minimumsystemversion":
            current?.minSystem = text
        case "description":
            if !text.isEmpty, current?.notes == nil {
                current?.notes = Self.plainText(fromHTML: text)
            }
        case "releasenoteslink":
            if !text.isEmpty, current?.notesLink == nil {
                current?.notesLink = text
            }
        default:
            break
        }
        current?.text = nil
    }

    /// 去掉 appcast 说明中的 HTML 标签，限制长度，便于界面展示
    private static func plainText(fromHTML html: String) -> String? {
        let stripped = html.replacingOccurrences(
            of: "<[^>]+>", with: " ", options: .regularExpression
        )
        let collapsed = stripped
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(2000))
    }
}

// MARK: - 后台更新提醒

/// 每天最多一次在后台检查 App Store / Sparkle 应用更新，有可用更新时发本地通知
@MainActor
enum UpdateBackgroundCheck {
    private static let lastCheckKey = "lastBackgroundUpdateCheck"

    static func checkIfDue() async {
        guard Preferences.shared.notificationsEnabled else { return }
        let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 24 * 3600 else { return }
        // 启动后延迟几秒再开始后台检查，避免与首屏竞争资源
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        let apps = await Task.detached(priority: .utility) { AppScanner.installedApps() }.value
        guard !apps.isEmpty else { return }
        let updates = await UpdateChecker.check(apps: apps) { _, _ in }
        UserDefaults.standard.set(Date(), forKey: lastCheckKey)
        let available = updates.filter { $0.isAvailable }.count
        UserDefaults.standard.set(available, forKey: "lastKnownUpdateCount")
        guard available > 0 else { return }
        // 后台静默检查不主动弹权限框，仅在已授权通知时提醒
        let auth = await CleanScheduler.notificationAuthorizationStatus()
        guard auth == .authorized else { return }
        await CleanScheduler.postNotification(
            title: L("有 {0} 个应用可更新", [String(describing: (available))]),
            body: L("打开 CleanOurMac 的「应用更新」查看新版本与更新说明")
        )
    }
}

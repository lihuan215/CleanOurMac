import Foundation

/// 规则驱动的扫描引擎
enum ScanEngine {
    struct Progress {
        let completed: Int
        let total: Int
        let currentRule: String
    }

    /// 单条规则最多保留的条目数（按体积降序），避免 UI 被海量小文件拖垮
    private static let maxEntriesPerRule = 300
    /// 单个条目的体积统计超时：云盘/异常挂载点可能让 open() 永久阻塞
    private static let entryTimeout: TimeInterval = 6
    /// 连续超时次数达到该值就判定规则不可用，直接放弃剩余条目
    private static let maxConsecutiveTimeouts = 6
    /// 单条规则的总耗时上限，避免个别阻塞目录把整次扫描拖到几分钟
    private static let ruleBudget: TimeInterval = 45

    struct EntryInfo {
        let size: Int64
        let modified: Date?
        let isDirectory: Bool
    }

    static func scan(
        rules: [ScanRule],
        token: ScanToken? = nil,
        progress: @escaping (Progress) -> Void
    ) async -> [RuleResult] {
        // 被排除的规则直接不参与扫描
        let active = rules.filter { !ExclusionStore.shared.isRuleExcluded($0.id) }
        guard !active.isEmpty else { return [] }
        let total = active.count
        var results: [RuleResult] = []

        await withTaskGroup(of: RuleResult.self) { group in
            var iterator = active.makeIterator()
            let concurrency = min(4, active.count)
            for _ in 0..<concurrency {
                guard let rule = iterator.next() else { break }
                group.addTask { await scanRule(rule, token: token) }
            }

            var completed = 0
            while let result = await group.next() {
                completed += 1
                results.append(result)
                let snapshot = Progress(completed: completed, total: total, currentRule: L(result.rule.name))
                DispatchQueue.main.async { progress(snapshot) }
                if let rule = iterator.next() {
                    group.addTask { await scanRule(rule, token: token) }
                }
            }
        }

        // 保持与规则定义一致的顺序
        let order = Dictionary(uniqueKeysWithValues: active.enumerated().map { ($1.id, $0) })
        return results.sorted { (order[$0.rule.id] ?? 0) < (order[$1.rule.id] ?? 0) }
    }

    static func scanRule(_ rule: ScanRule, token: ScanToken? = nil) async -> RuleResult {
        var result = RuleResult(rule: rule)
        guard !isCancelled(token) else { return result }

        var collected: [ScanEntry] = []
        var totalSize: Int64 = 0
        var consecutiveTimeouts = 0
        let deadline = Date().addingTimeInterval(ruleBudget)
        let ageLimit: Date? = rule.minAgeDays.flatMap {
            Calendar.current.date(byAdding: .day, value: -$0, to: Date())
        }

        for rawPath in rule.paths {
            if isCancelled(token) { break }
            if Date() > deadline {
                result.truncated = true
                return finish(result, collected: collected, totalSize: totalSize)
            }

            let expanded = (rawPath as NSString).expandingTildeInPath
            let hasWildcard = expanded.contains("*") || expanded.contains("?") || expanded.contains("[")
            let resolved = resolveRulePath(rawPath).filter { !MediaLibraryGuard.isProtected($0) }
            var items: [URL] = []

            switch rule.kind {
            case .entries:
                if hasWildcard {
                    // 通配路径（如 ~/.Trash/*、~/Library/Caches/*）的匹配项本身就是要清理的条目
                    items = resolved
                } else {
                    // 非通配路径是一个容器目录（如 ~/.npm/_cacache），取它的第一层子项
                    for root in resolved {
                        if isCancelled(token) { break }
                        // 目录读取本身也可能卡在内核 open() 上，必须同样加超时
                        guard let children = await bounded(entryTimeout, { FS.children(of: root) }) else {
                            result.skipped += 1
                            if Date() > deadline {
                                result.truncated = true
                                return finish(result, collected: collected, totalSize: totalSize)
                            }
                            continue
                        }
                        items.append(contentsOf: children)
                    }
                }
            case .files:
                for root in resolved {
                    if isCancelled(token) { break }
                    guard let files = await bounded(ruleBudget, { files(under: root) }) else {
                        result.skipped += 1
                        result.truncated = true
                        return finish(result, collected: collected, totalSize: totalSize)
                    }
                    items.append(contentsOf: files)
                }
            }

            for url in items {
                if isCancelled(token) { break }
                // 媒体资料库受系统保护，跳过以免反复触发授权弹窗
                if MediaLibraryGuard.isProtected(url) { continue }
                // 用户明确排除的路径不扫描
                if ExclusionStore.shared.isExcluded(url) { continue }
                guard let info = await measure(url) else {
                    // 超时或无权限：跳过但不影响其余条目
                    result.skipped += 1
                    consecutiveTimeouts += 1
                    if consecutiveTimeouts >= maxConsecutiveTimeouts || Date() > deadline {
                        result.truncated = true
                        return finish(result, collected: collected, totalSize: totalSize)
                    }
                    continue
                }
                consecutiveTimeouts = 0
                if Date() > deadline {
                    result.truncated = true
                    return finish(result, collected: collected, totalSize: totalSize)
                }
                guard info.size >= (rule.minSize ?? 0) else { continue }
                if let ageLimit, let modified = info.modified, modified > ageLimit { continue }
                totalSize += info.size
                if info.size > 0 {
                    collected.append(ScanEntry(url: url, size: info.size,
                                               modified: info.modified, isDirectory: info.isDirectory))
                }
            }
        }

        return finish(result, collected: collected, totalSize: totalSize)
    }

    private static func finish(_ result: RuleResult, collected: [ScanEntry], totalSize: Int64) -> RuleResult {
        var result = result
        let sorted = collected.sorted { $0.size > $1.size }
        result.entries = Array(sorted.prefix(maxEntriesPerRule))
        result.totalSize = totalSize
        return result
    }

    /// 解析规则路径；对 Containers/*/ 通配符先过滤受保护的媒体容器，避免 glob 触发系统授权弹窗
    private static func resolveRulePath(_ rawPath: String) -> [URL] {
        let expanded = (rawPath as NSString).expandingTildeInPath
        guard let marker = expanded.range(of: "/Library/Containers/*/") else {
            return FS.resolve(expanded)
        }
        let containersPath = String(expanded[..<marker.lowerBound]) + "/Library/Containers"
        let suffix = String(expanded[marker.upperBound...])
        guard let containers = try? FileManager.default.contentsOfDirectory(atPath: containersPath) else {
            return []
        }
        var results: [URL] = []
        for container in containers.sorted() {
            let containerURL = URL(fileURLWithPath: containersPath).appendingPathComponent(container)
            if MediaLibraryGuard.isProtected(containerURL) { continue }
            results.append(contentsOf: FS.resolve(containerURL.path + "/" + suffix))
        }
        return results
    }

    // MARK: - 带超时的阻塞调用

    private static func isCancelled(_ token: ScanToken?) -> Bool {
        token?.isCancelled == true || ScanCancellation.shared.isCancelled || Task.isCancelled
    }

    /// 在 libdispatch 工作线程上执行阻塞的文件系统调用，超时则放弃等待；
    /// 阻塞线程会泄漏（内核卡在 open()），但不会拖住整次扫描
    private static func bounded<T>(_ timeout: TimeInterval, _ work: @escaping () -> T) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let box = OnceResume<T>(continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                box.finish(work())
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                box.finish(nil)
            }
        }
    }

    private static func measure(_ url: URL) async -> EntryInfo? {
        await bounded(entryTimeout) {
            let info = FS.info(of: url)
            return EntryInfo(size: info.size, modified: info.modified, isDirectory: info.isDirectory)
        }
    }

    private static func files(under root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in true }
        ) else { return [] }

        var files: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            if MediaLibraryGuard.isProtected(url) {
                enumerator.skipDescendants()
                continue
            }
            let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if v?.isRegularFile == true, v?.isSymbolicLink != true {
                files.append(url)
            }
            if files.count > 5000 { break }
        }
        return files
    }
}

/// 保证 continuation 只被 resume 一次（超时与正常完成之间竞态）
final class OnceResume<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let continuation: CheckedContinuation<T?, Never>

    init(_ continuation: CheckedContinuation<T?, Never>) {
        self.continuation = continuation
    }

    func finish(_ value: T?) {
        lock.lock()
        if done {
            lock.unlock()
            return
        }
        done = true
        lock.unlock()
        continuation.resume(returning: value)
    }
}

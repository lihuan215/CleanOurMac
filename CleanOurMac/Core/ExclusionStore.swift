import Foundation

/// 排除项存储：路径与规则两类，任何扫描线程都可以安全读取
final class ExclusionStore {
    static let shared = ExclusionStore()

    private let lock = NSLock()
    private var paths: [String] = []
    private var ruleIDs: [String] = []

    private let pathsKey = "excludedPaths"
    private let rulesKey = "excludedRuleIDs"

    private init() {
        let defaults = UserDefaults.standard
        paths = defaults.stringArray(forKey: pathsKey) ?? []
        ruleIDs = defaults.stringArray(forKey: rulesKey) ?? []
    }

    // MARK: - 读取

    var allPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }

    var allRuleIDs: [String] {
        lock.lock()
        defer { lock.unlock() }
        return ruleIDs
    }

    /// 目标路径是否落在某个被排除的目录下
    func isExcluded(_ url: URL) -> Bool {
        let target = url.standardizedFileURL.path
        lock.lock()
        let list = paths
        lock.unlock()
        return list.contains { prefix in
            guard !prefix.isEmpty else { return false }
            if target == prefix { return true }
            let base = prefix.hasSuffix("/") ? prefix : prefix + "/"
            return target.hasPrefix(base)
        }
    }

    func isRuleExcluded(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ruleIDs.contains(id)
    }

    // MARK: - 写入

    /// 加入排除项，返回是否为新条目
    @discardableResult
    func add(path: String) -> Bool {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard !normalized.isEmpty, normalized != "/" else { return false }
        lock.lock()
        var added = false
        if !paths.contains(normalized) {
            paths.append(normalized)
            paths.sort()
            added = true
        }
        let snapshot = paths
        lock.unlock()
        UserDefaults.standard.set(snapshot, forKey: pathsKey)
        return added
    }

    func remove(path: String) {
        lock.lock()
        paths.removeAll { $0 == path }
        let snapshot = paths
        lock.unlock()
        UserDefaults.standard.set(snapshot, forKey: pathsKey)
    }

    func addRule(_ id: String) {
        lock.lock()
        if !ruleIDs.contains(id) { ruleIDs.append(id) }
        let snapshot = ruleIDs
        lock.unlock()
        UserDefaults.standard.set(snapshot, forKey: rulesKey)
    }

    func removeRule(_ id: String) {
        lock.lock()
        ruleIDs.removeAll { $0 == id }
        let snapshot = ruleIDs
        lock.unlock()
        UserDefaults.standard.set(snapshot, forKey: rulesKey)
    }

    /// 清空全部排除项
    func removeAll() {
        lock.lock()
        paths = []
        ruleIDs = []
        lock.unlock()
        UserDefaults.standard.removeObject(forKey: pathsKey)
        UserDefaults.standard.removeObject(forKey: rulesKey)
    }
}

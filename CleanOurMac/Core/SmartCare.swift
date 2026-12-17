import Foundation

/// 智能扫描中的一项体检结果
struct SmartCareItem: Identifiable {
    let id: String
    let title: String
    let detail: String
    let icon: String
    /// 可直接清理时为对应条目，需审阅时为空
    var entries: [ScanEntry]
    /// 展示与统计用的体积
    var size: Int64
    /// 是否可以直接一键清理
    let safe: Bool
    /// 需要用户进一步查看时跳转的模块
    let module: Module?

    var entryCount: Int { entries.count }
}

/// 智能扫描：把系统垃圾、隐私痕迹、大文件与重复文件汇总成一份体检报告
@MainActor
final class SmartCareModel: ObservableObject {
    private var scanToken: ScanToken?

    deinit {
        // 视图被淘汰时取消仍在跑的后台扫描
        scanToken?.cancel()
    }

    @Published var items: [SmartCareItem] = []
    @Published var selected: Set<String> = []
    @Published var scanning = false
    @Published var hasScanned = false
    @Published var phase = ""
    /// 当前正在扫描的磁贴类别；不依赖展示文案，避免界面语言变化后失效
    @Published var activeTileID: String?
    @Published var progress: Double = 0
    @Published var report: CleanReport?
    /// 每个安全类别本次已清理的体积，用于结果磁贴展示“已清理”
    @Published var cleanedFreed: [String: Int64] = [:]

    var selectedSize: Int64 {
        items.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    var selectedCount: Int {
        items.filter { selected.contains($0.id) && $0.safe }.reduce(0) { $0 + $1.entries.count }
    }

    /// 选中的条目里是否包含废纸篓内容（会彻底删除，无法恢复）
    var selectedContainsTrash: Bool {
        let trashPrefix = NSHomeDirectory() + "/.Trash/"
        return items.filter { selected.contains($0.id) && $0.safe }
            .flatMap { $0.entries }
            .contains { $0.path.hasPrefix(trashPrefix) }
    }

    var totalFound: Int64 {
        items.reduce(0) { $0 + $1.size }
    }

    var reviewItems: [SmartCareItem] {
        items.filter { !$0.safe && $0.size > 0 }
    }

    // MARK: - 扫描

    func scan() async {
        guard !scanning else { return }
        scanning = true
        hasScanned = false
        report = nil
        cleanedFreed = [:]
        items = []
        selected = []
        progress = 0
        let token = ScanToken()
        scanToken = token

        var found: [SmartCareItem] = []

        // 1. 系统垃圾（安全规则）
        activeTileID = "junk"
        phase = L("正在检查系统垃圾…")
        let rules = ScanRule.catalog().filter { $0.risk == .safe && $0.defaultSelected }
        let results: [RuleResult]
        if let cached = SafeScanCache.shared.cached(), !token.isCancelled {
            results = cached
            progress = 0.45
        } else {
            let scanned = await ScanEngine.scan(rules: rules, token: token) { [weak self] value in
                self?.progress = Double(value.completed) / Double(max(1, value.total)) * 0.45
            }
            if !token.isCancelled { SafeScanCache.shared.store(scanned) }
            results = scanned
        }
        let junkEntries = results.flatMap { $0.entries }
        let junkSize = results.reduce(0) { $0 + $1.totalSize }
        found.append(SmartCareItem(
            id: "junk",
            title: L("系统垃圾"),
            detail: L("缓存、日志、废纸篓与开发残留"),
            icon: "bubbles.and.sparkles",
            entries: junkEntries,
            size: junkSize,
            safe: true,
            module: .cleanup
        ))
        if token.isCancelled { finish(found); return }

        // 2. 隐私痕迹
        activeTileID = "privacy"
        phase = L("正在检查隐私痕迹…")
        progress = 0.5
        let privacy = await PrivacyScanner.scan(token: token)
        // 浏览器正在运行时跳过它的历史与缓存，避免破坏打开中的数据库
        let runningNames = privacy.runningBrowsers
        let privacyEntries = privacy.items
            .filter { item in !runningNames.contains { item.label.hasPrefix($0) } }
            .map { $0.entry }
        let privacySize = privacyEntries.reduce(0) { $0 + $1.size }
        let skippedBrowsers = privacyEntries.count < privacy.items.count
        found.append(SmartCareItem(
            id: "privacy",
            title: L("隐私痕迹"),
            detail: privacy.items.isEmpty
                ? L("没有发现浏览记录或最近项目")
                : (skippedBrowsers
                    ? L("浏览历史、缓存与最近记录（已跳过运行中的浏览器）")
                    : L("浏览历史、缓存与最近使用记录")),
            icon: "hand.raised",
            entries: privacyEntries,
            size: privacySize,
            safe: true,
            module: .privacy
        ))
        if token.isCancelled { finish(found); return }

        // 3. 大文件（只提示，不直接删除）
        activeTileID = "large"
        phase = L("正在查找大文件…")
        progress = 0.62
        let largeThreshold = LargeFileScanner.Threshold.medium
        let largeScan = await LargeFileScanner.scan(threshold: largeThreshold.rawValue, token: token) { [weak self] ratio in
            self?.progress = 0.62 + 0.18 * ratio
        }
        let large = largeScan.files
        found.append(SmartCareItem(
            id: "large",
            title: L("大文件"),
            detail: large.isEmpty
                ? L("没有超过 100 MB 的文件")
                : L("{0} 个超过 100 MB 的文件，建议逐一确认", [String(describing: (large.count))]),
            icon: "externaldrive.fill",
            entries: [],
            size: large.reduce(0) { $0 + $1.size },
            safe: false,
            module: .largeFiles
        ))
        if token.isCancelled { finish(found); return }

        // 4. 重复文件（只统计可回收体积，不直接删除）
        activeTileID = "duplicates"
        phase = L("正在比对重复文件…")
        progress = 0.82
        let duplicates = await DuplicateScanner.scan(minSize: DuplicateScanner.defaultMinSize, token: token) { [weak self] value in
            self?.progress = 0.82 + 0.17 * value.ratio
        }
        let wasted = duplicates.reduce(0) { $0 + $1.wasted }
        found.append(SmartCareItem(
            id: "duplicates",
            title: L("重复文件"),
            detail: duplicates.isEmpty
                ? L("没有发现内容完全相同的文件")
                : L("{0} 组重复文件，每组保留一份原文件", [String(describing: (duplicates.count))]),
            icon: "doc.on.doc",
            entries: [],
            size: wasted,
            safe: false,
            module: .duplicates
        ))

        finish(found)
    }

    /// 扫描完成或被用户停止：都保留已经扫到的结果
    private func finish(_ found: [SmartCareItem]) {
        // 保留全部磁贴（含 0 结果的大文件/重复文件），避免把“无需处理”误显示为“未扫描”
        items = found
        selected = Set(found.filter { $0.safe && $0.size > 0 }.map { $0.id })
        if scanToken?.isCancelled == true {
            phase = L("已停止扫描，结果可能不完整")
        } else {
            progress = 1
            phase = L("扫描完成")
        }
        scanning = false
        hasScanned = true
        activeTileID = nil
    }

    /// 用户点“停止”
    func cancelScan() {
        scanToken?.cancel()
        phase = L("正在停止…")
    }

    /// 回到初始状态，允许重新体检
    func reset() {
        items = []
        selected = []
        report = nil
        cleanedFreed = [:]
        phase = ""
        progress = 0
        scanning = false
        hasScanned = false
        activeTileID = nil
    }

    // MARK: - 选择

    func toggle(_ item: SmartCareItem) {
        guard item.safe, item.size > 0 else { return }
        if selected.contains(item.id) {
            selected.remove(item.id)
        } else {
            selected.insert(item.id)
        }
    }

    func isSelected(_ item: SmartCareItem) -> Bool {
        selected.contains(item.id)
    }

    // MARK: - 清理

    func clean() async {
        let entries = items
            .filter { selected.contains($0.id) && $0.safe }
            .flatMap { $0.entries }
        guard !entries.isEmpty else { return }

        let report = await Cleaner.trash(entries)
        self.report = report

        // 试运行只列结果，不动列表、不写历史
        if report.preview { return }

        let removed = Set(report.removed)
        for index in items.indices where items[index].safe {
            let removedEntries = items[index].entries.filter { removed.contains($0.path) }
            let freed = removedEntries.reduce(0) { $0 + $1.size }
            if freed > 0 {
                cleanedFreed[items[index].id, default: 0] += freed
            }
            let remain = items[index].entries.filter { !removed.contains($0.path) }
            items[index].entries = remain
            items[index].size = remain.reduce(0) { $0 + $1.size }
        }
        // 保留已清理的类别，让结果磁贴能显示“已清理”状态
        selected = selected.filter { id in items.contains { $0.id == id && $0.safe && $0.size > 0 } }

        HistoryStore.shared.append(ActivityRecord(
            kind: .smartCare,
            title: L("智能扫描清理"),
            detail: L("移除 {0} 项，失败 {1} 项", [String(describing: (report.removedCount)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removedCount,
            restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
        ))
    }
}

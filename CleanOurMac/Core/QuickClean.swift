import Foundation

/// 菜单栏「快速清理」：只处理安全且默认勾选的规则，不触碰需要人工确认的条目
enum QuickClean {
    struct Outcome {
        /// 扫描命中的总大小（含因权限无法删除的部分）
        var scanned: Int64 = 0
        var report = CleanReport()
    }

    /// 扫描结果：把「扫描」与「执行删除」拆开，便于 UI 在清理前插入确认步骤
    struct Plan {
        var entries: [ScanEntry] = []
        var scanned: Int64 = 0

        var totalSize: Int64 {
            entries.reduce(0) { $0 + $1.size }
        }

        /// 是否包含废纸篓条目（会永久删除，无法恢复）
        var containsTrash: Bool {
            let trashPrefix = NSHomeDirectory() + "/.Trash/"
            return entries.contains { $0.path.hasPrefix(trashPrefix) }
        }
    }

    static func scanPlan(progress: @escaping (ScanEngine.Progress) -> Void) async -> Plan {
        let rules = ScanRule.catalog().filter { $0.risk == .safe && $0.defaultSelected }
        guard !rules.isEmpty else { return Plan() }

        if let cached = await MainActor.run(body: { SafeScanCache.shared.cached() }) {
            let entries = cached.flatMap { $0.entries }
            let scanned = cached.reduce(0) { $0 + $1.totalSize }
            return Plan(entries: entries, scanned: scanned)
        }

        // 清掉上一次“停止扫描”留下的标记，否则这里会立刻中止
        ScanCancellation.shared.begin()
        let results = await ScanEngine.scan(rules: rules, progress: progress)
        await MainActor.run { SafeScanCache.shared.store(results) }
        let entries = results.flatMap { $0.entries }
        let scanned = results.reduce(0) { $0 + $1.totalSize }
        return Plan(entries: entries, scanned: scanned)
    }

    static func execute(_ plan: Plan, label: String = L("快速清理")) async -> Outcome {
        guard !plan.entries.isEmpty else { return Outcome(scanned: plan.scanned) }
        let report = await Cleaner.trash(plan.entries)
        // 试运行只展示结果，不写入活动记录
        if !report.preview, report.removedCount > 0 {
            HistoryStore.shared.append(ActivityRecord(
                kind: .cleanup,
                title: label,
                detail: L("清理系统垃圾与开发缓存，失败 {0} 项", [String(describing: (report.failures.count))]),
                freed: report.freed,
                itemCount: report.removedCount,
                restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
            ))
        }
        return Outcome(scanned: plan.scanned, report: report)
    }

    static func run(label: String = L("快速清理"), progress: @escaping (ScanEngine.Progress) -> Void) async -> Outcome {
        let plan = await scanPlan(progress: progress)
        return await execute(plan, label: label)
    }
}

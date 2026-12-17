import Foundation

/// 菜单栏「快速清理」：只处理安全且默认勾选的规则，不触碰需要人工确认的条目
enum QuickClean {
    struct Outcome {
        /// 扫描命中的总大小（含因权限无法删除的部分）
        var scanned: Int64 = 0
        var report = CleanReport()
    }

    static func run(label: String = L("快速清理"), progress: @escaping (ScanEngine.Progress) -> Void) async -> Outcome {
        let rules = ScanRule.catalog().filter { $0.risk == .safe && $0.defaultSelected }
        guard !rules.isEmpty else { return Outcome() }

        // 清掉上一次“停止扫描”留下的标记，否则这里会立刻中止
        ScanCancellation.shared.begin()
        let results = await ScanEngine.scan(rules: rules, progress: progress)
        let entries = results.flatMap { $0.entries }
        let scanned = results.reduce(0) { $0 + $1.totalSize }
        guard !entries.isEmpty else { return Outcome(scanned: scanned) }

        let report = await Cleaner.trash(entries)
        // 试运行只展示结果，不写入活动记录
        if !report.preview, report.removedCount > 0 {
            HistoryStore.shared.append(ActivityRecord(
                kind: .cleanup,
                title: label,
                detail: L("清理系统垃圾与开发缓存，失败 {0} 项", [String(describing: (report.failures.count))]),
                freed: report.freed,
                itemCount: report.removedCount
            ))
        }
        return Outcome(scanned: scanned, report: report)
    }
}

import Foundation

/// 一条活动记录
struct ActivityRecord: Codable, Identifiable {
    enum Kind: String, Codable {
        case cleanup, uninstall, optimize
        case smartCare, privacy, duplicates, similarImages, largeFiles, mail, loginItem, updater
    }

    let id: UUID
    let date: Date
    let kind: Kind
    let title: String
    let detail: String
    var freed: Int64
    let itemCount: Int
    /// 原路径 -> 废纸篓路径，存在时可从活动记录还原
    var restoreMap: [String: String]?
    /// 已经放回原处的条目数
    var restoredCount: Int?

    init(kind: Kind, title: String, detail: String, freed: Int64, itemCount: Int,
         restoreMap: [String: String]? = nil, restoredCount: Int? = nil) {
        self.id = UUID()
        self.date = Date()
        self.kind = kind
        self.title = title
        self.detail = detail
        self.freed = freed
        self.itemCount = itemCount
        self.restoreMap = restoreMap
        self.restoredCount = restoredCount
    }
}

/// 一次还原操作的结果，逐项给出失败原因
struct RestoreOutcome {
    var restored = 0
    var failed = 0
    /// 条目已不在废纸篓（可能已被手动清空）
    var missing = 0
    var failures: [(path: String, reason: String)] = []
}

/// 活动历史，落盘到应用支持目录
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    /// 单条记录最多保留的还原映射数量，避免 history.json 膨胀
    private static let maxRestoreMapEntries = 1000

    @Published private(set) var records: [ActivityRecord] = []

    private let fileURL: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        let dir = base.appendingPathComponent("CleanOurMac", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("history.json")
        load()
    }

    func append(_ record: ActivityRecord) {
        var record = record
        record.restoreMap = Self.sanitize(record.restoreMap)
        records.insert(record, at: 0)
        if records.count > 300 { records = Array(records.prefix(300)) }
        save()
    }

    func clear() {
        records = []
        save()
    }

    /// 把记录里仍在废纸篓的条目放回原位置
    @discardableResult
    func restore(_ record: ActivityRecord) -> RestoreOutcome {
        var outcome = RestoreOutcome()
        guard let map = record.restoreMap, !map.isEmpty else { return outcome }
        var remaining = map
        let fm = FileManager.default
        var restoredBytes: Int64 = 0
        var restoredCount = 0

        let trashRoot = URL(fileURLWithPath: NSHomeDirectory() + "/.Trash", isDirectory: true)
            .resolvingSymlinksInPath().path
        for (original, trashed) in map {
            let destination = URL(fileURLWithPath: original)
            let source = URL(fileURLWithPath: trashed)
            guard fm.fileExists(atPath: trashed) else {
                remaining.removeValue(forKey: original)
                outcome.missing += 1
                continue
            }
            // 只信任确实位于废纸篓内的源路径与仍在校验白名单内的目标路径
            let sourceParent = source.deletingLastPathComponent().resolvingSymlinksInPath().path
            guard sourceParent == trashRoot || sourceParent.hasPrefix(trashRoot + "/"),
                  let safeDestination = DeletionGuard.authorize(destination).url else {
                outcome.failed += 1
                outcome.failures.append((original, L("安全校验未通过：受保护路径")))
                continue
            }
            guard !fm.fileExists(atPath: safeDestination.path) else {
                outcome.failed += 1
                outcome.failures.append((original, L("目标位置已存在同名文件")))
                continue
            }
            let itemSize = FS.allocatedSize(of: source)
            do {
                try fm.createDirectory(at: safeDestination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: source, to: safeDestination)
                remaining.removeValue(forKey: original)
                restoredBytes += itemSize
                restoredCount += 1
                outcome.restored += 1
            } catch {
                outcome.failed += 1
                outcome.failures.append((original, error.localizedDescription))
            }
        }

        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index].restoreMap = remaining.isEmpty ? nil : remaining
            records[index].restoredCount = (records[index].restoredCount ?? 0) + restoredCount
            records[index].freed = max(0, records[index].freed - restoredBytes)
            save()
        }
        return outcome
    }

    /// 去掉已不存在的废纸篓映射并按上限截断，防止历史记录无限膨胀
    private static func sanitize(_ map: [String: String]?) -> [String: String]? {
        guard var map = map, !map.isEmpty else { return nil }
        map = map.filter { FileManager.default.fileExists(atPath: $0.value) }
        if map.count > maxRestoreMapEntries {
            let kept = map.prefix(maxRestoreMapEntries)
            map = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        return map.isEmpty ? nil : map
    }

    var totalFreed: Int64 {
        records.reduce(0) { $0 + $1.freed }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        records = (try? decoder.decode([ActivityRecord].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(records) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

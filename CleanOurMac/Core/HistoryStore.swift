import Foundation

/// 一条活动记录
struct ActivityRecord: Codable, Identifiable {
    enum Kind: String, Codable {
        case cleanup, uninstall, optimize
        case smartCare, privacy, duplicates, largeFiles, mail, loginItem
    }

    let id: UUID
    let date: Date
    let kind: Kind
    let title: String
    let detail: String
    let freed: Int64
    let itemCount: Int
    /// 原路径 -> 废纸篓路径，存在时可从活动记录还原
    var restoreMap: [String: String]?

    init(kind: Kind, title: String, detail: String, freed: Int64, itemCount: Int,
         restoreMap: [String: String]? = nil) {
        self.id = UUID()
        self.date = Date()
        self.kind = kind
        self.title = title
        self.detail = detail
        self.freed = freed
        self.itemCount = itemCount
        self.restoreMap = restoreMap
    }
}

/// 活动历史，落盘到应用支持目录
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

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
    func restore(_ record: ActivityRecord) -> (restored: Int, failed: Int) {
        guard let map = record.restoreMap, !map.isEmpty else { return (0, 0) }
        var remaining = map
        var restored = 0
        var failed = 0
        let fm = FileManager.default

        let trashRoot = URL(fileURLWithPath: NSHomeDirectory() + "/.Trash", isDirectory: true)
            .resolvingSymlinksInPath().path
        for (original, trashed) in map {
            let destination = URL(fileURLWithPath: original)
            let source = URL(fileURLWithPath: trashed)
            guard fm.fileExists(atPath: trashed) else {
                remaining.removeValue(forKey: original)
                continue
            }
            // 只信任确实位于废纸篓内的源路径与仍在校验白名单内的目标路径
            let sourceParent = source.deletingLastPathComponent().resolvingSymlinksInPath().path
            guard sourceParent == trashRoot || sourceParent.hasPrefix(trashRoot + "/"),
                  let safeDestination = DeletionGuard.authorize(destination).url else {
                failed += 1
                continue
            }
            guard !fm.fileExists(atPath: original) else {
                failed += 1
                continue
            }
            do {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: source, to: safeDestination)
                remaining.removeValue(forKey: original)
                restored += 1
            } catch {
                failed += 1
            }
        }

        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index].restoreMap = remaining.isEmpty ? nil : remaining
            save()
        }
        return (restored, failed)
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

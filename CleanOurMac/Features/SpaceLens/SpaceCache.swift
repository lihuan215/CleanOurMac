import Foundation

struct SpaceCacheMeta: Codable, Identifiable, Equatable {
    let id: String
    let rootPath: String
    let total: Int64
    let scannedAt: Date

    var rootURL: URL { URL(fileURLWithPath: rootPath) }
    var displayName: String {
        let name = rootURL.lastPathComponent
        return name.isEmpty ? rootPath : name
    }
}

private struct SpaceCacheRecord: Codable {
    let rootPath: String
    let total: Int64
    let totals: [String: Int64]
    let categories: [String: [String: Int64]]
    let scannedAt: Date
    let scannedFiles: Int
    let scannedDirs: Int
    let skipNoise: Bool
}

enum SpaceCacheStore {
    private static let lock = NSLock()
    private static let maxRecent = 8
    /// 缓存超过 24 小时后不再自动复用，改为重新扫描
    static let maxCacheAge: TimeInterval = 24 * 3600

    private static var directoryURL: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support.appendingPathComponent("CleanOurMac/SpaceCache", isDirectory: true)
    }

    private static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(value)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? PropertyListDecoder().decode(type, from: data)
    }

    static func loadIndex() -> [SpaceCacheMeta] {
        lock.lock()
        defer { lock.unlock() }
        return readIndexLocked()
    }

    static func load(rootURL: URL) -> SpaceSnapshot? {
        let canonicalRoot = SpaceScanner.canonical(rootURL)
        lock.lock()
        let metas = readIndexLocked()
        guard let meta = metas.first(where: { $0.rootPath == canonicalRoot.path }),
              let fileURL = cacheFileURL(id: meta.id),
              let data = try? Data(contentsOf: fileURL),
              let record = decode(SpaceCacheRecord.self, from: data) else {
            lock.unlock()
            return nil
        }
        lock.unlock()

        var categories: [String: [SpaceCategory: Int64]] = [:]
        for (path, breakdown) in record.categories {
            var map: [SpaceCategory: Int64] = [:]
            for (raw, size) in breakdown {
                if let category = SpaceCategory(rawValue: raw) {
                    map[category] = size
                }
            }
            categories[path] = map
        }
        return SpaceSnapshot(root: URL(fileURLWithPath: record.rootPath),
                             total: record.total,
                             totals: record.totals,
                             categoryTotals: categories,
                             cancelled: false,
                             scannedFiles: record.scannedFiles,
                             scannedDirs: record.scannedDirs,
                             scannedAt: record.scannedAt,
                             skipNoise: record.skipNoise)
    }

    static func save(_ snapshot: SpaceSnapshot) {
        guard !snapshot.cancelled, snapshot.total > 0 else { return }
        let encodedCategories = snapshot.categoryTotals.mapValues { breakdown in
            Dictionary(uniqueKeysWithValues: breakdown.map { ($0.key.rawValue, $0.value) })
        }
        let record = SpaceCacheRecord(rootPath: snapshot.root.path,
                                      total: snapshot.total,
                                      totals: snapshot.totals,
                                      categories: encodedCategories,
                                      scannedAt: snapshot.scannedAt,
                                      scannedFiles: snapshot.scannedFiles,
                                      scannedDirs: snapshot.scannedDirs,
                                      skipNoise: snapshot.skipNoise)
        guard let data = encode(record) else { return }

        lock.lock()
        defer { lock.unlock() }
        guard let dir = directoryURL else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var metas = readIndexLocked()
        let replacedIDs = metas.filter { $0.rootPath == snapshot.root.path }.map(\.id)
        metas.removeAll { $0.rootPath == snapshot.root.path }
        for oldID in replacedIDs {
            if let oldURL = cacheFileURL(id: oldID) { try? FileManager.default.removeItem(at: oldURL) }
        }

        let id = UUID().uuidString
        let fileURL = dir.appendingPathComponent("\(id).plist")
        guard (try? data.write(to: fileURL, options: .atomic)) != nil else { return }
        metas.insert(SpaceCacheMeta(id: id,
                                    rootPath: snapshot.root.path,
                                    total: snapshot.total,
                                    scannedAt: snapshot.scannedAt), at: 0)
        if metas.count > maxRecent {
            for removed in metas.dropFirst(maxRecent) {
                if let removedURL = cacheFileURL(id: removed.id) {
                    try? FileManager.default.removeItem(at: removedURL)
                }
            }
            metas = Array(metas.prefix(maxRecent))
        }
        if let indexData = encode(metas) {
            try? indexData.write(to: dir.appendingPathComponent("index.plist"), options: .atomic)
        }
    }

    private static func cacheFileURL(id: String) -> URL? {
        directoryURL?.appendingPathComponent("\(id).plist")
    }

    private static func readIndexLocked() -> [SpaceCacheMeta] {
        guard let url = directoryURL?.appendingPathComponent("index.plist"),
              let data = try? Data(contentsOf: url),
              let metas = decode([SpaceCacheMeta].self, from: data) else {
            return []
        }
        return metas.sorted { $0.scannedAt > $1.scannedAt }
    }
}

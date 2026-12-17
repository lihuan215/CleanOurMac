import Foundation
import Darwin
import CryptoKit

/// 重复文件扫描结果
struct DuplicateFile: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let modified: Date?

    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

struct DuplicateGroup: Identifiable {
    let hash: String
    let size: Int64
    /// 按修改时间升序，第一个视为“原始文件”
    let files: [DuplicateFile]

    var id: String { hash }

    /// 除保留一份外的可回收体积
    var wasted: Int64 { size * Int64(max(0, files.count - 1)) }
}

/// 重复文件扫描：先按体积分组，再用首尾 4KB 预筛，最后全量 SHA-256 确认
enum DuplicateScanner {
    struct Progress {
        let stage: String
        let ratio: Double
    }

    static var defaultRoots: [URL] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return ["Desktop", "Downloads", "Documents", "Pictures", "Movies"]
            .map { home.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 单个文件至少 1MB 才参与比对，避免海量小文件
    static let defaultMinSize: Int64 = 1_048_576
    /// 参与完整哈希的文件上限
    private static let maxCandidates = 4000

    static func scan(
        roots: [URL] = defaultRoots,
        minSize: Int64 = defaultMinSize,
        token: ScanToken? = nil,
        progress: @escaping (Progress) -> Void
    ) async -> [DuplicateGroup] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let groups = perform(roots: roots, minSize: minSize, token: token) { stage, ratio in
                    DispatchQueue.main.async {
                        progress(Progress(stage: stage, ratio: ratio))
                    }
                }
                continuation.resume(returning: groups)
            }
        }
    }

    // MARK: - 流程

    private static func perform(
        roots: [URL],
        minSize: Int64,
        token: ScanToken?,
        report: @escaping (String, Double) -> Void
    ) -> [DuplicateGroup] {
        report(L("正在收集文件…"), 0.02)

        // 第一阶段：按逻辑体积分组（用 fileSize 而不是分配大小，避免同一文件在不同卷上分配大小不一致导致漏判）
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isPackageKey,
                                      .fileSizeKey, .contentModificationDateKey]
        var bySize: [Int64: [(url: URL, modified: Date?)]] = [:]
        // 硬链接指向同一 inode，只保留一份参与比对，避免把同一份数据误判为可回收副本
        var seenIdentities: Set<String> = []

        for root in roots {
            if ScanToken.cancelled(token) { return [] }
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in true }
            ) else { continue }

            while let url = enumerator.nextObject() as? URL {
                if ScanToken.cancelled(token) { break }
                if MediaLibraryGuard.isProtected(url) {
                    enumerator.skipDescendants()
                    continue
                }
                if ExclusionStore.shared.isExcluded(url) { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let size = Int64(values.fileSize ?? 0)
                guard size >= minSize else { continue }
                if let identity = fileIdentity(url), !seenIdentities.insert(identity).inserted {
                    continue
                }
                bySize[size, default: []].append((url, values.contentModificationDate))
            }
        }

        var candidates = bySize.filter { $0.value.count > 1 }
        if candidates.isEmpty || ScanToken.cancelled(token) { return [] }

        // 体积相同的文件总量过大时，优先保留体积更大的分组
        var flatCount = candidates.values.reduce(0) { $0 + $1.count }
        if flatCount > maxCandidates {
            let ordered = candidates.sorted { $0.key > $1.key }
            var trimmed: [Int64: [(url: URL, modified: Date?)]] = [:]
            flatCount = 0
            for (size, items) in ordered {
                if flatCount >= maxCandidates { break }
                trimmed[size] = items
                flatCount += items.count
            }
            candidates = trimmed
        }

        // 第二阶段：首尾 4KB 预哈希
        report(L("正在预筛候选文件…"), 0.25)
        var prefixed: [String: (size: Int64, items: [(url: URL, modified: Date?)])] = [:]
        var processed = 0
        for (size, items) in candidates {
            for item in items {
                if ScanToken.cancelled(token) { break }
                processed += 1
                guard let edge = edgeDigest(url: item.url, size: size, token: token) else { continue }
                let key = "\(size)-\(edge)"
                prefixed[key, default: (size, [])].items.append(item)
            }
            let ratio = 0.25 + 0.25 * (Double(processed) / Double(max(1, flatCount)))
            report(L("正在预筛候选文件…"), min(0.5, ratio))
        }

        let narrowed = prefixed.filter { $0.value.items.count > 1 }
        guard !narrowed.isEmpty else { return [] }

        // 第三阶段：全量 SHA-256（并发哈希，瓶颈阶段）
        report(L("正在校验文件内容…"), 0.5)
        struct Pending {
            let size: Int64
            let url: URL
            let modified: Date?
        }
        var pending: [Pending] = []
        for (_, entry) in narrowed {
            for item in entry.items {
                pending.append(Pending(size: entry.size, url: item.url, modified: item.modified))
            }
        }
        guard !pending.isEmpty else { return [] }

        var digests = [String?](repeating: nil, count: pending.count)
        let digestLock = NSLock()
        var checked = 0
        let total = pending.count
        DispatchQueue.concurrentPerform(iterations: total) { index in
            if ScanToken.cancelled(token) { return }
            let item = pending[index]
            let digest = autoreleasepool { fullDigest(url: item.url, token: token) }
            digestLock.lock()
            digests[index] = digest
            checked += 1
            let done = checked
            digestLock.unlock()
            if done % 16 == 0 || done == total {
                report(L("正在校验文件内容…"), min(1, 0.5 + 0.5 * Double(done) / Double(total)))
            }
        }

        var byKey: [String: [DuplicateFile]] = [:]
        for (index, item) in pending.enumerated() {
            guard let digest = digests[index] else { continue }
            let key = "\(item.size)-\(digest)"
            byKey[key, default: []].append(
                DuplicateFile(url: item.url, size: item.size, modified: item.modified)
            )
        }
        let groups: [DuplicateGroup] = byKey.compactMap { key, files in
            guard files.count > 1 else { return nil }
            let sorted = files.sorted {
                ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast)
            }
            return DuplicateGroup(hash: key, size: sorted[0].size, files: sorted)
        }

        report(L("整理结果…"), 1)
        return groups.sorted {
            if $0.wasted == $1.wasted { return $0.size > $1.size }
            return $0.wasted > $1.wasted
        }
    }

    // MARK: - 哈希

    /// 文件的物理身份（设备号 + inode），用于识别硬链接
    private static func fileIdentity(_ url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return "\(info.st_dev)-\(info.st_ino)"
    }

    /// 首尾各 4KB 的哈希，用来快速排除不同文件
    private static func edgeDigest(url: URL, size: Int64, token: ScanToken?) -> String? {
        guard !ScanToken.cancelled(token) else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        if let head = try? handle.read(upToCount: 4096), !head.isEmpty {
            hasher.update(data: head)
        }
        if size > 8192, (try? handle.seek(toOffset: UInt64(size - 4096))) != nil,
           let tail = try? handle.read(upToCount: 4096) {
            hasher.update(data: tail)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 全量哈希，1MB 分片读取避免占用内存
    private static func fullDigest(url: URL, token: ScanToken?) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        var empty = true
        while true {
            guard !ScanToken.cancelled(token) else { return nil }
            guard let data = try? handle.read(upToCount: 1 << 20), !data.isEmpty else { break }
            empty = false
            hasher.update(data: data)
        }
        guard !empty else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

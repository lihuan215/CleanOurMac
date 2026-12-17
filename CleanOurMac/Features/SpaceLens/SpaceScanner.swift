import SwiftUI
import Darwin

// MARK: - 数据

struct DirNode: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let isDirectory: Bool
    let category: SpaceCategory
    let composition: [SpaceCategory: Int64]

    var id: String { url.path }
    var name: String { url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent }

    static func == (lhs: DirNode, rhs: DirNode) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// 面向清理决策的文件类型分类（不再单独统计代码，代码归入文档）
enum SpaceCategory: String, CaseIterable, Codable {
    case video
    case image
    case audio
    case document
    case archive
    case app
    case other

    private static let videoExt: Set<String> = ["mp4", "mov", "mkv", "avi", "m4v", "flv", "wmv", "webm"]
    private static let imageExt: Set<String> = ["jpg", "jpeg", "png", "heic", "gif", "tiff", "bmp", "webp", "raw", "cr2", "nef"]
    private static let audioExt: Set<String> = ["mp3", "m4a", "aac", "wav", "flac", "aiff", "caf"]
    private static let archiveExt: Set<String> = ["zip", "rar", "7z", "tar", "gz", "bz2", "xz", "dmg", "iso", "pkg"]
    private static let documentExt: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
        "txt", "rtf", "md", "epub", "csv",
        "swift", "m", "mm", "h", "c", "cpp", "js", "ts", "tsx", "py", "go", "rs",
        "java", "kt", "rb", "php", "json", "yml", "yaml", "sh", "css", "html"
    ]

    static func fileCategory(for name: String) -> SpaceCategory {
        let ext: String
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            let suffix = name.index(after: dot)
            ext = suffix < name.endIndex ? String(name[suffix...]).lowercased() : ""
        } else {
            ext = ""
        }
        if ext.isEmpty { return .other }
        if videoExt.contains(ext) { return .video }
        if imageExt.contains(ext) { return .image }
        if audioExt.contains(ext) { return .audio }
        if archiveExt.contains(ext) { return .archive }
        if documentExt.contains(ext) { return .document }
        if ext == "app" { return .app }
        return .other
    }

    static func dominant(in composition: [SpaceCategory: Int64]) -> SpaceCategory {
        composition.max { $0.value < $1.value }?.key ?? .other
    }

    var title: String {
        switch self {
        case .video: return L("视频")
        case .image: return L("图片")
        case .audio: return L("音频")
        case .document: return L("文档")
        case .archive: return L("压缩包")
        case .app: return L("应用")
        case .other: return L("其他")
        }
    }

    var color: Color {
        switch self {
        case .video: return Color(hex: 0x5B8CFF)
        case .image: return Color(hex: 0xE9719F)
        case .audio: return Color(hex: 0xE8B44C)
        case .document: return Color(hex: 0x35C9A8)
        case .archive: return Color(hex: 0xA97BEA)
        case .app: return Color(hex: 0xEF8A5B)
        case .other: return Color(hex: 0x8A929E)
        }
    }
}

struct SpaceScanOptions: Equatable {
    /// 跳过隐藏目录、系统 Library 以及 node_modules / DerivedData 等噪声目录
    var skipNoise: Bool = true
}

struct SpaceScanProgress: Equatable {
    var files: Int = 0
    var directories: Int = 0
    var bytes: Int64 = 0
}

struct SpaceSnapshot {
    let root: URL
    let total: Int64
    /// 每个目录的累计体积（含自身文件与所有子目录）
    let totals: [String: Int64]
    /// 每个目录的内容类型构成（递归累计）
    let categoryTotals: [String: [SpaceCategory: Int64]]
    /// 用户中途停止时为 true，结果只覆盖已遍历的部分
    var cancelled: Bool = false
    var scannedFiles: Int = 0
    var scannedDirs: Int = 0
    var scannedAt: Date = Date()
    var skipNoise: Bool = true
}

enum SpaceScanner {
    /// 统一路径格式，避免 /tmp 与 /private/tmp、/var 与 /private/var 之类的符号链接导致统计键对不上
    static func canonical(_ url: URL) -> URL {
        let path = url.standardizedFileURL.path
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved))
        }
        return url.standardizedFileURL
    }

    private static let noiseNames: Set<String> = [
        "node_modules", "DerivedData", "Pods", "__pycache__"
    ]

    /// 单次遍历算出整棵树的目录体积与类型构成
    static func measure(root: URL,
                        options: SpaceScanOptions = SpaceScanOptions(),
                        token: ScanToken? = nil,
                        progress: @escaping (SpaceScanProgress) -> Void = { _ in }) -> SpaceSnapshot {
        let rootURL = canonical(root)
        let state = ScanState(options: options, token: token, progress: progress)
        let tracker = HardlinkTracker()
        _ = scanDirectory(path: rootURL.path,
                          name: rootURL.lastPathComponent,
                          allowParallel: true,
                          options: options,
                          token: token,
                          state: state,
                          tracker: tracker)
        let total = state.totals[rootURL.path] ?? 0
        return SpaceSnapshot(root: rootURL,
                             total: total,
                             totals: state.totals,
                             categoryTotals: state.categories,
                             cancelled: state.cancelled,
                             scannedFiles: state.files,
                             scannedDirs: state.dirs,
                             scannedAt: Date(),
                             skipNoise: options.skipNoise)
    }

    private static func scanDirectory(path: String,
                                      name: String,
                                      allowParallel: Bool,
                                      options: SpaceScanOptions,
                                      token: ScanToken?,
                                      state: ScanState,
                                      tracker: HardlinkTracker) -> (size: Int64, aggregate: [SpaceCategory: Int64]) {
        if ScanToken.cancelled(token) {
            state.markCancelled()
            return (0, [:])
        }
        state.addDirectory()

        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        var directoryItems: [(name: String, path: String)] = []
        var ownSize: Int64 = 0
        var ownAggregate: [SpaceCategory: Int64] = [:]
        var fileCount = 0
        var fileBytes: Int64 = 0
        let homeLibrary = NSHomeDirectory() + "/Library"

        for childName in names {
            if ScanToken.cancelled(token) {
                state.markCancelled()
                break
            }
            if shouldSkip(childName, parentPath: path, homeLibrary: homeLibrary, options: options) { continue }
            let childPath = path + "/" + childName
            var st = stat()
            guard childPath.withCString({ lstat($0, &st) }) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK { continue }
            if mode == S_IFDIR {
                directoryItems.append((childName, childPath))
            } else if mode == S_IFREG {
                if st.st_nlink > 1 && tracker.isDuplicate(dev: st.st_dev, ino: st.st_ino) { continue }
                var bytes = Int64(st.st_blocks) * 512
                if bytes <= 0 { bytes = Int64(st.st_size) }
                guard bytes > 0 else { continue }
                let category = SpaceCategory.fileCategory(for: childName)
                ownSize += bytes
                ownAggregate[category, default: 0] += bytes
                fileCount += 1
                fileBytes += bytes
            }
        }
        if fileCount > 0 {
            state.addFiles(count: fileCount, bytes: fileBytes)
        }

        var totalSize = ownSize
        var aggregate = ownAggregate

        func mergeChild(_ child: ScannedChild) {
            totalSize += child.size
            for (key, value) in child.aggregate {
                aggregate[key, default: 0] += value
            }
        }

        if allowParallel && directoryItems.count > 1 {
            var results = [(size: Int64, aggregate: [SpaceCategory: Int64])?](repeating: nil, count: directoryItems.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: directoryItems.count) { index in
                let item = directoryItems[index]
                let result = scanDirectory(path: item.path,
                                           name: item.name,
                                           allowParallel: false,
                                           options: options,
                                           token: token,
                                           state: state,
                                           tracker: tracker)
                lock.lock()
                results[index] = result
                lock.unlock()
            }
            for item in results {
                if let item { mergeChild(ScannedChild(size: item.size, aggregate: item.aggregate)) }
            }
        } else {
            for item in directoryItems {
                let result = scanDirectory(path: item.path,
                                           name: item.name,
                                           allowParallel: false,
                                           options: options,
                                           token: token,
                                           state: state,
                                           tracker: tracker)
                mergeChild(ScannedChild(size: result.size, aggregate: result.aggregate))
            }
        }

        let selfAggregate: [SpaceCategory: Int64]
        if name.lowercased().hasSuffix(".app") {
            selfAggregate = [.app: totalSize]
        } else {
            selfAggregate = aggregate
        }
        state.record(directory: path, size: totalSize, aggregate: selfAggregate)
        return (totalSize, selfAggregate)
    }

    private struct ScannedChild {
        let size: Int64
        let aggregate: [SpaceCategory: Int64]
    }

    private static func shouldSkip(_ name: String,
                                   parentPath: String,
                                   homeLibrary: String,
                                   options: SpaceScanOptions) -> Bool {
        let childPath = parentPath + "/" + name
        if name.lowercased().hasSuffix(".photoslibrary") { return true }
        if (name == "Music" || name == "TV" || name == "MusicMedia"), parentPath == NSHomeDirectory() + "/Music" {
            return true
        }
        if parentPath.hasSuffix("/Library/Containers"), name.hasPrefix("com.apple.Music") || name.hasPrefix("com.apple.TV") {
            return true
        }
        if parentPath.hasSuffix("/Library/Group Containers"), name.hasPrefix("group.com.apple.Music") || name.hasPrefix("group.com.apple.TV") {
            return true
        }
        if options.skipNoise {
            if name.hasPrefix(".") { return true }
            if noiseNames.contains(name) { return true }
            if childPath == homeLibrary { return true }
        }
        return false
    }

    /// 取某个目录的直接子项（体积与类型构成来自快照）
    static func children(of url: URL, in snapshot: SpaceSnapshot) -> [DirNode] {
        let directory = canonical(url)
        let items = (try? FileManager.default.contentsOfDirectory(at: directory,
                                                                 includingPropertiesForKeys: nil,
                                                                 options: [])) ?? []
        var nodes: [DirNode] = []
        for item in items {
            guard !MediaLibraryGuard.isProtected(item) else { continue }
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            let isDir = values?.isDirectory == true
            let itemPath = item.path
            let canonicalPath = canonical(item).path
            let directorySize = snapshot.totals[itemPath] ?? snapshot.totals[canonicalPath] ?? 0
            let size: Int64
            var composition: [SpaceCategory: Int64]
            let category: SpaceCategory
            if isDir {
                size = directorySize
                if item.pathExtension.lowercased() == "app" {
                    category = .app
                    composition = [.app: size]
                } else {
                    let breakdown = snapshot.categoryTotals[itemPath] ?? snapshot.categoryTotals[canonicalPath] ?? [:]
                    composition = breakdown.filter { $0.value > 0 }
                    category = SpaceCategory.dominant(in: composition)
                }
            } else {
                var st = stat()
                let ok = item.path.withCString({ lstat($0, &st) }) == 0
                let allocated = Int64(st.st_blocks) * 512
                size = ok ? (allocated > 0 ? allocated : Int64(st.st_size)) : 0
                let fileCategory = SpaceCategory.fileCategory(for: item.lastPathComponent)
                category = fileCategory
                composition = [fileCategory: size]
            }
            guard size > 0 else { continue }
            nodes.append(DirNode(url: item, size: size, isDirectory: isDir,
                                 category: category, composition: composition))
        }
        return nodes.sorted { $0.size > $1.size }
    }
}

// MARK: - 扫描状态（线程安全）

private final class ScanState {
    let options: SpaceScanOptions
    let token: ScanToken?
    let progress: (SpaceScanProgress) -> Void
    private let lock = NSLock()
    private var lastProgressAt = Date.distantPast

    private(set) var totals: [String: Int64] = [:]
    private(set) var categories: [String: [SpaceCategory: Int64]] = [:]
    private(set) var files = 0
    private(set) var dirs = 0
    private(set) var bytes: Int64 = 0
    private(set) var cancelled = false

    init(options: SpaceScanOptions, token: ScanToken?, progress: @escaping (SpaceScanProgress) -> Void) {
        self.options = options
        self.token = token
        self.progress = progress
    }

    func addFiles(count: Int, bytes: Int64) {
        var snapshotProgress: SpaceScanProgress?
        lock.lock()
        files += count
        self.bytes += bytes
        let now = Date()
        if now.timeIntervalSince(lastProgressAt) > 0.12 {
            lastProgressAt = now
            snapshotProgress = SpaceScanProgress(files: files, directories: dirs, bytes: self.bytes)
        }
        lock.unlock()
        if let snapshotProgress { progress(snapshotProgress) }
    }

    func addDirectory() {
        lock.lock()
        dirs += 1
        lock.unlock()
    }

    func record(directory: String, size: Int64, aggregate: [SpaceCategory: Int64]) {
        lock.lock()
        totals[directory] = size
        categories[directory] = aggregate
        lock.unlock()
    }

    func markCancelled() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

private final class HardlinkTracker {
    private struct Key: Hashable {
        let dev: dev_t
        let ino: ino_t
    }
    private let lock = NSLock()
    private var seen: Set<Key> = []

    func isDuplicate(dev: dev_t, ino: ino_t) -> Bool {
        let key = Key(dev: dev, ino: ino)
        lock.lock()
        defer { lock.unlock() }
        if seen.contains(key) { return true }
        seen.insert(key)
        return false
    }
}

// MARK: - 矩形树图布局（squarified）

enum TreemapLayout {
    static func layout(weights: [CGFloat], in rect: CGRect) -> [CGRect] {
        var result = [CGRect](repeating: .zero, count: weights.count)
        guard !weights.isEmpty, rect.width > 4, rect.height > 4 else { return result }
        let total = weights.reduce(0, +)
        guard total > 0 else { return result }

        let scale = (rect.width * rect.height) / total
        let areas = weights.map { $0 * scale }
        var free = rect
        var start = 0

        while start < areas.count {
            let side = min(free.width, free.height)
            guard side > 0 else { break }

            var end = start + 1
            var row = [areas[start]]
            var best = worst(row, side)
            while end < areas.count {
                var candidate = row
                candidate.append(areas[end])
                let ratio = worst(candidate, side)
                if ratio <= best {
                    row = candidate
                    best = ratio
                    end += 1
                } else {
                    break
                }
            }

            let rowSum = row.reduce(0, +)
            guard rowSum > 0 else { break }

            if free.width >= free.height {
                // 宽边更长：沿高度方向排成一列，列宽由该行总面积决定
                let thickness = rowSum / free.height
                var y = free.minY
                for (offset, area) in row.enumerated() {
                    let height = thickness > 0 ? area / thickness : 0
                    result[start + offset] = CGRect(x: free.minX, y: y, width: thickness, height: height)
                    y += height
                }
                free = CGRect(x: free.minX + thickness, y: free.minY,
                              width: max(0, free.width - thickness), height: free.height)
            } else {
                // 高边更长：沿宽度方向排成一行，行高由该行总面积决定
                let thickness = rowSum / free.width
                var x = free.minX
                for (offset, area) in row.enumerated() {
                    let width = thickness > 0 ? area / thickness : 0
                    result[start + offset] = CGRect(x: x, y: free.minY, width: width, height: thickness)
                    x += width
                }
                free = CGRect(x: free.minX, y: free.minY + thickness,
                              width: free.width, height: max(0, free.height - thickness))
            }
            start = end
        }
        return result
    }

    private static func worst(_ areas: [CGFloat], _ side: CGFloat) -> CGFloat {
        let sum = areas.reduce(0, +)
        guard sum > 0, side > 0 else { return .greatestFiniteMagnitude }
        let thickness = sum / side
        guard let mx = areas.max(), let mn = areas.min(), mn > 0, thickness > 0 else {
            return .greatestFiniteMagnitude
        }
        return max(mx / (thickness * thickness), (thickness * thickness) / mn)
    }
}

import SwiftUI
import Darwin

// MARK: - 数据

struct DirNode: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let isDirectory: Bool

    var id: String { url.path }
    var name: String { url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent }

    var category: SpaceCategory { SpaceCategory(url: url, isDirectory: isDirectory) }
}

/// 按文件类型分类着色，让树图一眼能看出空间被什么占据
enum SpaceCategory: String, CaseIterable {
    case folder
    case video
    case image
    case audio
    case archive
    case code
    case document
    case app
    case other

    private static let videoExt: Set<String> = ["mp4", "mov", "mkv", "avi", "m4v", "flv", "wmv", "webm"]
    private static let imageExt: Set<String> = ["jpg", "jpeg", "png", "heic", "gif", "tiff", "bmp", "webp", "raw", "cr2", "nef"]
    private static let audioExt: Set<String> = ["mp3", "m4a", "aac", "wav", "flac", "aiff", "caf"]
    private static let archiveExt: Set<String> = ["zip", "rar", "7z", "tar", "gz", "bz2", "xz", "dmg", "iso", "pkg"]
    private static let codeExt: Set<String> = ["swift", "m", "mm", "h", "c", "cpp", "js", "ts", "tsx", "py", "go", "rs", "java", "kt", "rb", "php", "json", "yml", "yaml", "sh", "css", "html"]
    private static let docExt: Set<String> = ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "txt", "rtf", "md", "epub"]

    init(url: URL, isDirectory: Bool) {
        if isDirectory {
            self = url.pathExtension.lowercased() == "app" ? .app : .folder
            return
        }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case _ where Self.videoExt.contains(ext): self = .video
        case _ where Self.imageExt.contains(ext): self = .image
        case _ where Self.audioExt.contains(ext): self = .audio
        case _ where Self.archiveExt.contains(ext): self = .archive
        case _ where Self.codeExt.contains(ext): self = .code
        case _ where Self.docExt.contains(ext): self = .document
        case "app": self = .app
        default: self = .other
        }
    }

    var title: String {
        switch self {
        case .folder: return L("文件夹")
        case .video: return L("视频")
        case .image: return L("图片")
        case .audio: return L("音频")
        case .archive: return L("压缩包")
        case .code: return L("代码")
        case .document: return L("文档")
        case .app: return L("应用")
        case .other: return L("其他")
        }
    }

    var color: Color {
        switch self {
        case .folder: return Color(hex: 0x7E8CA0)
        case .video: return Color(hex: 0x5B8CFF)
        case .image: return Color(hex: 0xE9719F)
        case .audio: return Color(hex: 0xE8B44C)
        case .archive: return Color(hex: 0xA97BEA)
        case .code: return Color(hex: 0x35C9A8)
        case .document: return Color(hex: 0x69AFD6)
        case .app: return Color(hex: 0xEF8A5B)
        case .other: return Color(hex: 0x8A929E)
        }
    }
}

struct SpaceSnapshot {
    let root: URL
    let total: Int64
    /// 每个目录的累计体积（含自身文件与所有子目录）
    let totals: [String: Int64]
    /// 用户中途停止时为 true，结果只覆盖已遍历的部分
    var cancelled: Bool = false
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

    /// 单次遍历算出整棵树的目录体积
    static func measure(root: URL, token: ScanToken? = nil, progress: @escaping (Int64) -> Void) -> SpaceSnapshot {
        let root = canonical(root)
        var own: [String: Int64] = [root.path: 0]
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
                                      .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]

        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        )

        var counter: Int64 = 0
        var cancelled = false
        while let url = enumerator?.nextObject() as? URL {
            if ScanToken.cancelled(token) {
                cancelled = true
                break
            }
            if MediaLibraryGuard.isProtected(url) {
                enumerator?.skipDescendants()
                continue
            }
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isSymbolicLink == true { continue }
            let parent = url.deletingLastPathComponent().path
            if v.isDirectory == true {
                if own[url.path] == nil { own[url.path] = 0 }
            } else if v.isRegularFile == true {
                let bytes = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? v.fileSize ?? 0)
                own[parent, default: 0] += bytes
                counter += bytes
                if counter > 40_000_000 {
                    counter = 0
                    progress(bytes)
                }
            }
        }

        // 自底向上累加
        var totals = own
        let dirs = own.keys.sorted {
            $0.components(separatedBy: "/").count > $1.components(separatedBy: "/").count
        }
        for path in dirs {
            let parent = (path as NSString).deletingLastPathComponent
            guard parent != path, totals[parent] != nil else { continue }
            totals[parent, default: 0] += totals[path] ?? 0
        }
        return SpaceSnapshot(root: root, total: totals[root.path] ?? 0, totals: totals, cancelled: cancelled)
    }

    /// 取某个目录的直接子项（体积来自快照）
    static func children(of url: URL, in snapshot: SpaceSnapshot) -> [DirNode] {
        let directory = canonical(url)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey,
                                         .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: directory,
                                                                 includingPropertiesForKeys: Array(keys),
                                                                 options: [])) ?? []
        var nodes: [DirNode] = []
        for item in items {
            guard !MediaLibraryGuard.isProtected(item) else { continue }
            guard let v = try? item.resourceValues(forKeys: keys) else { continue }
            if v.isSymbolicLink == true { continue }
            let isDir = v.isDirectory == true
            let canonicalPath = canonical(item).path
            let size = isDir
                ? (snapshot.totals[item.path] ?? snapshot.totals[canonicalPath] ?? 0)
                : Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? v.fileSize ?? 0)
            guard size > 0 else { continue }
            nodes.append(DirNode(url: item, size: size, isDirectory: isDir))
        }
        return nodes.sorted { $0.size > $1.size }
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

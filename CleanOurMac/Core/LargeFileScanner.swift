import Foundation
import UniformTypeIdentifiers

/// 一个大文件条目
struct LargeFile: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let modified: Date?
    let lastAccessed: Date?
    let category: Category

    var id: String { url.path }
    var name: String { url.lastPathComponent }

    enum Category: String, CaseIterable, Identifiable {
        case video, image, audio, document, archive, installer, other

        var id: String { rawValue }

        var title: String {
            switch self {
            case .video: return L("视频")
            case .image: return L("图片")
            case .audio: return L("音频")
            case .document: return L("文档")
            case .archive: return L("压缩包")
            case .installer: return L("安装包")
            case .other: return L("其他")
            }
        }

        var icon: String {
            switch self {
            case .video: return "film"
            case .image: return "photo"
            case .audio: return "music.note"
            case .document: return "doc.text"
            case .archive: return "archivebox"
            case .installer: return "shippingbox"
            case .other: return "doc"
            }
        }
    }
}

/// 在常用目录中找出超过阈值的大文件
enum LargeFileScanner {
    /// 可选的体积阈值
    enum Threshold: Int64, CaseIterable, Identifiable {
        case medium = 104_857_600      // 100 MB
        case large = 524_288_000       // 500 MB
        case huge = 1_073_741_824      // 1 GB

        var id: Int64 { rawValue }

        var title: String {
            switch self {
            case .medium: return "100 MB"
            case .large: return "500 MB"
            case .huge: return "1 GB"
            }
        }
    }

    static var defaultRoots: [URL] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return ["Desktop", "Downloads", "Documents", "Movies", "Music", "Pictures"]
            .map { home.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    struct ScanResult {
        var files: [LargeFile] = []
        /// 是否有目录因权限错误、条目上限或用户取消而未能完整扫描
        var incomplete = false
    }

    /// 扫描并返回按体积降序排列的结果
    static func scan(
        threshold: Int64,
        roots: [URL] = defaultRoots,
        token: ScanToken? = nil,
        progress: @escaping (Double) -> Void
    ) async -> ScanResult {
        guard !roots.isEmpty else { return ScanResult() }

        return await withTaskGroup(of: ScanResult.self) { group in
            for root in roots {
                group.addTask {
                    // 文件枚举是阻塞调用，放到独立线程避免占用协作线程池
                    await Task.detached(priority: .utility) {
                        collect(under: root, threshold: threshold, token: token)
                    }.value
                }
            }

            var result = ScanResult()
            var finished = 0
            for await batch in group {
                finished += 1
                result.files.append(contentsOf: batch.files)
                result.incomplete = result.incomplete || batch.incomplete
                let ratio = Double(finished) / Double(roots.count)
                DispatchQueue.main.async { progress(ratio) }
            }
            result.files.sort { $0.size > $1.size }
            return result
        }
    }

    private static func collect(under root: URL, threshold: Int64, token: ScanToken?) -> ScanResult {
        var result = ScanResult()
        guard !MediaLibraryGuard.isProtected(root) else { return result }
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey,
            .totalFileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey, .contentAccessDateKey
        ]
        let flags = ScanFlags()
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in
                // 权限错误或目录不可读：标记结果不完整
                flags.incomplete = true
                return true
            }
        ) else {
            result.incomplete = true
            return result
        }

        var visited = 0

        while let url = enumerator.nextObject() as? URL {
            if ScanToken.cancelled(token) {
                flags.incomplete = true
                break
            }
            if MediaLibraryGuard.isProtected(url) {
                enumerator.skipDescendants()
                continue
            }
            if ExclusionStore.shared.isExcluded(url) { continue }
            visited += 1
            // 单个根目录最多检查 5 万个条目，避免异常目录结构拖垮扫描
            if visited > 50_000 {
                flags.incomplete = true
                break
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                flags.incomplete = true
                continue
            }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard values.isRegularFile == true else { continue }

            let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            guard size >= threshold else { continue }
            result.files.append(LargeFile(url: url, size: size,
                                          modified: values.contentModificationDate,
                                          lastAccessed: values.contentAccessDate,
                                          category: category(for: url)))
        }
        result.incomplete = result.incomplete || flags.incomplete
        return result
    }

    private final class ScanFlags {
        var incomplete = false
    }

    /// 依据文件类型归类
    static func category(for url: URL) -> LargeFile.Category {
        let ext = url.pathExtension.lowercased()
        if ["dmg", "pkg", "mpkg", "iso", "xip", "img"].contains(ext) { return .installer }
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) || type.conforms(to: .zip) { return .archive }
        if type.conforms(to: .pdf) || type.conforms(to: .text)
            || type.conforms(to: .spreadsheet) || type.conforms(to: .presentation) {
            return .document
        }
        return .other
    }
}

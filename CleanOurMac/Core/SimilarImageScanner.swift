import Foundation
import Vision
import ImageIO
import CoreGraphics

/// 相似图片组中的一张图片
struct SimilarFile: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let modified: Date?
    let width: Int
    let height: Int

    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var pixels: Int { width * height }
}

struct SimilarGroup: Identifiable {
    let id: String
    /// 已按“分辨率 + 体积”降序，第一张为推荐保留的版本
    let files: [SimilarFile]

    var best: SimilarFile { files[0] }

    var wasted: Int64 {
        files.dropFirst().reduce(0) { $0 + $1.size }
    }
}

/// 相似图片扫描：Vision 特征向量两两比较，距离小于阈值即归为一组
enum SimilarImageScanner {
    struct Options {
        var maxImages = 600
        var minSize: Int64 = 50 * 1024
        /// 特征距离阈值，越小越严格
        var threshold: Float = 0.32
    }

    struct Progress {
        let phase: String
        let ratio: Double
    }

    private static let allowedExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif", "bmp"
    ]

    static var defaultRoots: [URL] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return ["Pictures", "Desktop", "Downloads"]
            .map { home.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func scan(
        roots: [URL] = defaultRoots,
        options: Options = Options(),
        token: ScanToken? = nil,
        progress: @escaping (Progress) -> Void
    ) async -> [SimilarGroup] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let groups = perform(roots: roots, options: options, token: token) { phase, ratio in
                    DispatchQueue.main.async {
                        progress(Progress(phase: phase, ratio: ratio))
                    }
                }
                continuation.resume(returning: groups)
            }
        }
    }

    // MARK: - 流程

    private struct Entry {
        let file: SimilarFile
        let print: VNFeaturePrintObservation
    }

    private static func perform(
        roots: [URL],
        options: Options,
        token: ScanToken?,
        report: @escaping (String, Double) -> Void
    ) -> [SimilarGroup] {
        report(L("正在收集图片…"), 0.02)
        let files = collectImages(roots: roots, options: options, token: token)
        guard files.count > 1 else { return [] }

        report(L("正在提取图片特征…"), 0.08)
        var entries: [Entry] = []
        for (index, file) in files.enumerated() {
            if ScanToken.cancelled(token) { break }
            autoreleasepool {
                guard let print = featurePrint(for: file.url) else { return }
                entries.append(Entry(file: file, print: print))
            }
            let ratio = 0.08 + 0.55 * (Double(index + 1) / Double(files.count))
            report(L("正在提取图片特征…"), min(0.63, ratio))
        }
        guard entries.count > 1 else { return [] }

        report(L("正在比对相似度…"), 0.65)
        var union = UnionFind(count: entries.count)
        for i in 0..<entries.count {
            if ScanToken.cancelled(token) { break }
            for j in (i + 1)..<entries.count {
                if ScanToken.cancelled(token) { break }
                var distance: Float = 0
                guard (try? entries[i].print.computeDistance(&distance, to: entries[j].print)) != nil else { continue }
                if distance < options.threshold {
                    union.join(i, j)
                }
            }
            if i % 20 == 0 {
                let ratio = 0.65 + 0.34 * (Double(i) / Double(entries.count))
                report(L("正在比对相似度…"), min(0.99, ratio))
            }
        }

        var buckets: [Int: [SimilarFile]] = [:]
        for index in entries.indices {
            buckets[union.find(index), default: []].append(entries[index].file)
        }

        let groups: [SimilarGroup] = buckets.values
            .filter { $0.count > 1 }
            .enumerated()
            .map { offset, items in
                let sorted = items.sorted {
                    if $0.pixels == $1.pixels { return $0.size > $1.size }
                    return $0.pixels > $1.pixels
                }
                return SimilarGroup(id: "similar-\(offset)", files: sorted)
            }
            .sorted {
                if $0.wasted == $1.wasted { return $0.files.count > $1.files.count }
                return $0.wasted > $1.wasted
            }

        report(L("整理结果…"), 1)
        return groups
    }

    private static func collectImages(roots: [URL], options: Options, token: ScanToken?) -> [SimilarFile] {
        var files: [SimilarFile] = []
        var seen: Set<String> = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey,
                                      .totalFileAllocatedSizeKey, .fileSizeKey,
                                      .contentModificationDateKey]

        for root in roots {
            if ScanToken.cancelled(token) { return files }
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in true }
            ) else { continue }

            while let url = enumerator.nextObject() as? URL {
                if ScanToken.cancelled(token) { return files }
                if MediaLibraryGuard.isProtected(url) {
                    enumerator.skipDescendants()
                    continue
                }
                if ExclusionStore.shared.isExcluded(url) { continue }
                guard files.count < options.maxImages else { return files }
                guard allowedExtensions.contains(url.pathExtension.lowercased()) else { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                guard values.isRegularFile == true, !seen.contains(url.path) else { continue }
                let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                guard size >= options.minSize else { continue }
                let dims = pixelSize(of: url)
                guard dims.width > 0, dims.height > 0 else { continue }
                seen.insert(url.path)
                files.append(SimilarFile(
                    url: url,
                    size: size,
                    modified: values.contentModificationDate,
                    width: dims.width,
                    height: dims.height
                ))
            }
        }
        return files
    }

    private static func pixelSize(of url: URL) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else {
            return (0, 0)
        }
        return (width, height)
    }

    private static func featurePrint(for url: URL) -> VNFeaturePrintObservation? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: thumbnail, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first as? VNFeaturePrintObservation else {
            return nil
        }
        return observation
    }
}

/// 并查集，用于把相似度达标的图片聚成一类
private struct UnionFind {
    private var parent: [Int]
    private var rank: [Int]

    init(count: Int) {
        parent = Array(0..<count)
        rank = Array(repeating: 0, count: count)
    }

    mutating func find(_ value: Int) -> Int {
        var value = value
        while parent[value] != value {
            parent[value] = parent[parent[value]]
            value = parent[value]
        }
        return value
    }

    mutating func join(_ a: Int, _ b: Int) {
        let rootA = find(a)
        let rootB = find(b)
        guard rootA != rootB else { return }
        if rank[rootA] < rank[rootB] {
            parent[rootA] = rootB
        } else if rank[rootA] > rank[rootB] {
            parent[rootB] = rootA
        } else {
            parent[rootB] = rootA
            rank[rootA] += 1
        }
    }
}

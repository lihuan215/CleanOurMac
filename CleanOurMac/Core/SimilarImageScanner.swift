import Foundation
import AppKit
import Vision
import ImageIO
import CoreGraphics
import CryptoKit
import Photos

/// 相似图片组中的一张图片
struct SimilarFile: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let modified: Date?
    let width: Int
    let height: Int
    /// 清晰度评分（拉普拉斯方差），越高越清晰
    var sharpness: Double = 0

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

    /// 并发提取特征时的线程安全收集器
    private final class FeatureCollector {
        private let lock = NSLock()
        private var storage: [Entry?]
        private var finished = 0

        init(count: Int) {
            storage = Array(repeating: nil, count: count)
        }

        func record(_ entry: Entry?, at index: Int) -> Int {
            lock.lock()
            defer { lock.unlock() }
            storage[index] = entry
            finished += 1
            return finished
        }

        var entries: [Entry] {
            lock.lock()
            defer { lock.unlock() }
            return storage.compactMap { $0 }
        }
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
        let collector = FeatureCollector(count: files.count)
        let collected = files
        DispatchQueue.concurrentPerform(iterations: collected.count) { index in
            if ScanToken.cancelled(token) {
                _ = collector.record(nil, at: index)
                return
            }
            var entry: Entry?
            autoreleasepool {
                if let analysis = analyze(url: collected[index].url) {
                    var file = collected[index]
                    file.sharpness = analysis.sharpness
                    entry = Entry(file: file, print: analysis.print)
                }
            }
            let finished = collector.record(entry, at: index)
            if finished % 8 == 0 || finished == collected.count {
                let ratio = 0.08 + 0.55 * (Double(finished) / Double(collected.count))
                report(L("正在提取图片特征…"), min(0.63, ratio))
            }
        }
        let entries = collector.entries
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
            .map { items in
                let sorted = items.sorted {
                    if abs($0.sharpness - $1.sharpness) > 0.01 { return $0.sharpness > $1.sharpness }
                    if $0.pixels == $1.pixels { return $0.size > $1.size }
                    return $0.pixels > $1.pixels
                }
                // 用成员路径的哈希生成稳定分组 ID，避免重扫后字典遍历顺序变化导致 ID 漂移
                let key = sorted.map { $0.url.path }.sorted().joined(separator: "|")
                let digest = SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
                return SimilarGroup(id: "similar-\(digest)", files: sorted)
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

    private static func analyze(url: URL) -> (print: VNFeaturePrintObservation, sharpness: Double)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        guard let print = featurePrint(for: thumbnail) else { return nil }
        return (print, sharpnessScore(of: thumbnail))
    }

    private static func featurePrint(for cgImage: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first as? VNFeaturePrintObservation else {
            return nil
        }
        return observation
    }

    /// 拉普拉斯方差作为清晰度评分：边缘越锐利方差越大
    static func sharpnessScore(of image: CGImage) -> Double {
        let width = 64
        let height = 64
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &pixels, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return 0
        }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var sum = 0.0
        var sumSq = 0.0
        var count = 0.0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let index = y * width + x
                let value = Double(pixels[index - 1]) + Double(pixels[index + 1])
                    + Double(pixels[index - width]) + Double(pixels[index + width])
                    - 4 * Double(pixels[index])
                sum += value
                sumSq += value * value
                count += 1
            }
        }
        guard count > 0 else { return 0 }
        let mean = sum / count
        return max(0, sumSq / count - mean * mean)
    }
}

/// 照片图库中的一张照片
struct PhotoAssetItem: Identifiable, Hashable {
    let id: String
    let created: Date?
    let width: Int
    let height: Int
    /// 清晰度评分（拉普拉斯方差），越高越清晰
    var sharpness: Double = 0

    var pixels: Int { width * height }
}

struct PhotoSimilarGroup: Identifiable {
    let id: String
    /// 已按分辨率与时间排序，第一张为推荐保留
    let assets: [PhotoAssetItem]

    var best: PhotoAssetItem { assets[0] }
    var wastedCount: Int { max(0, assets.count - 1) }
}

/// 照片图库（Photos.app）相似照片扫描：
/// - 通过 PhotoKit 读取图库，需要用户授权
/// - 删除通过 `PHAssetChangeRequest.deleteAssets` 移入系统「最近删除」，30 天内可恢复
enum PhotoLibraryScanner {
    struct Options {
        var maxAssets = 800
        /// 特征距离阈值，越小越严格
        var threshold: Float = 0.32
    }

    static var authorizationStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    static func requestAuthorization() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current != .notDetermined { return current }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: status)
            }
        }
    }

    static func scan(
        options: Options = Options(),
        token: ScanToken? = nil,
        progress: @escaping (Double) -> Void
    ) async -> [PhotoSimilarGroup] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let groups = perform(options: options, token: token) { ratio in
                    DispatchQueue.main.async { progress(ratio) }
                }
                continuation.resume(returning: groups)
            }
        }
    }

    // MARK: - 流程

    private struct Entry {
        let asset: PhotoAssetItem
        let print: VNFeaturePrintObservation
    }

    private final class Collector {
        private let lock = NSLock()
        private var storage: [Entry?]
        private var finished = 0

        init(count: Int) { storage = Array(repeating: nil, count: count) }

        func record(_ entry: Entry?, at index: Int) -> Int {
            lock.lock()
            defer { lock.unlock() }
            storage[index] = entry
            finished += 1
            return finished
        }

        var entries: [Entry] {
            lock.lock()
            defer { lock.unlock() }
            return storage.compactMap { $0 }
        }
    }

    private static func perform(
        options: Options,
        token: ScanToken?,
        report: @escaping (Double) -> Void
    ) -> [PhotoSimilarGroup] {
        report(0.02)
        let fetchOptions = PHFetchOptions()
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: .image, options: fetchOptions)
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, stop in
            if ScanToken.cancelled(token) || assets.count >= options.maxAssets {
                stop.pointee = true
                return
            }
            guard asset.pixelWidth > 0, asset.pixelHeight > 0 else { return }
            assets.append(asset)
        }
        guard assets.count > 1 else {
            report(1)
            return []
        }

        report(0.08)
        let collector = Collector(count: assets.count)
        DispatchQueue.concurrentPerform(iterations: assets.count) { index in
            if ScanToken.cancelled(token) {
                _ = collector.record(nil, at: index)
                return
            }
            let asset = assets[index]
            var entry: Entry?
            autoreleasepool {
                if let image = synchronousImage(for: asset, targetSize: CGSize(width: 256, height: 256)),
                   let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   let print = featurePrint(for: cgImage) {
                    entry = Entry(
                        asset: PhotoAssetItem(
                            id: asset.localIdentifier,
                            created: asset.creationDate,
                            width: asset.pixelWidth,
                            height: asset.pixelHeight,
                            sharpness: SimilarImageScanner.sharpnessScore(of: cgImage)
                        ),
                        print: print
                    )
                }
            }
            let finished = collector.record(entry, at: index)
            if finished % 8 == 0 || finished == assets.count {
                report(min(0.63, 0.08 + 0.55 * Double(finished) / Double(assets.count)))
            }
        }

        let entries = collector.entries
        guard entries.count > 1 else {
            report(1)
            return []
        }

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
                report(min(0.99, 0.65 + 0.34 * Double(i) / Double(entries.count)))
            }
        }

        var buckets: [Int: [PhotoAssetItem]] = [:]
        for index in entries.indices {
            buckets[union.find(index), default: []].append(entries[index].asset)
        }

        let groups: [PhotoSimilarGroup] = buckets.values
            .filter { $0.count > 1 }
            .map { items in
                let sorted = items.sorted {
                    if abs($0.sharpness - $1.sharpness) > 0.01 { return $0.sharpness > $1.sharpness }
                    if $0.pixels == $1.pixels {
                        return ($0.created ?? .distantPast) > ($1.created ?? .distantPast)
                    }
                    return $0.pixels > $1.pixels
                }
                let key = sorted.map(\.id).sorted().joined(separator: "|")
                let digest = SHA256.hash(data: Data(key.utf8)).prefix(8)
                    .map { String(format: "%02x", $0) }.joined()
                return PhotoSimilarGroup(id: "photos-\(digest)", assets: sorted)
            }
            .sorted {
                if $0.assets.count == $1.assets.count { return $0.best.pixels > $1.best.pixels }
                return $0.assets.count > $1.assets.count
            }

        report(1)
        return groups
    }

    private static func synchronousImage(for asset: PHAsset, targetSize: CGSize) -> NSImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        var output: NSImage?
        PHImageManager.default().requestImage(
            for: asset, targetSize: targetSize, contentMode: .aspectFill, options: options
        ) { image, _ in
            output = image
        }
        return output
    }

    private static func featurePrint(for cgImage: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first as? VNFeaturePrintObservation else {
            return nil
        }
        return observation
    }

    // MARK: - 缩略图与删除

    static func loadThumbnail(for identifier: String, targetSize: CGSize) async -> NSImage? {
        await withCheckedContinuation { continuation in
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
            guard let asset = fetch.firstObject else {
                continuation.resume(returning: nil)
                return
            }
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = false
            PHImageManager.default().requestImage(
                for: asset, targetSize: targetSize, contentMode: .aspectFill, options: options
            ) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    /// 删除照片：由系统弹窗确认后移入「最近删除」，不是永久删除
    static func delete(assetIDs: [String]) async -> (ok: Bool, message: String?) {
        guard !assetIDs.isEmpty else { return (true, nil) }
        var assets: [PHAsset] = []
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: assetIDs, options: nil)
        fetch.enumerateObjects { asset, _, _ in assets.append(asset) }
        guard !assets.isEmpty else { return (false, L("所选照片已不存在")) }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }, completionHandler: { success, error in
                continuation.resume(returning: (
                    success,
                    success ? nil : (error?.localizedDescription ?? L("删除失败"))
                ))
            })
        }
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

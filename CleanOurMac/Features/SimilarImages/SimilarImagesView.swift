import SwiftUI
import AppKit
import ImageIO

// MARK: - 缩略图缓存

final class ThumbCache {
    static let shared = ThumbCache()

    private let cache = NSCache<NSString, NSImage>()

    func cached(_ url: URL) -> NSImage? {
        cache.object(forKey: url.path as NSString)
    }

    func load(_ url: URL, maxPixel: Int = 360) -> NSImage? {
        if let cached = cached(url) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.setObject(image, forKey: url.path as NSString)
        return image
    }
}

struct LocalThumb: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Theme.card
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(Theme.textFaint)
            }
        }
        .task(id: url) {
            if let cachedImage = ThumbCache.shared.cached(url) {
                image = cachedImage
                return
            }
            let loaded = await Task.detached(priority: .utility) {
                ThumbCache.shared.load(url)
            }.value
            image = loaded
        }
    }
}

// MARK: - 模型

@MainActor
final class SimilarImagesModel: ObservableObject {
    private var scanToken: ScanToken?

    deinit {
        // 视图被淘汰时取消仍在跑的后台扫描
        scanToken?.cancel()
    }

    @Published var groups: [SimilarGroup] = []
    @Published var selected: Set<String> = []
    @Published var scanning = false
    @Published var hasScanned = false
    @Published var phase = ""
    @Published var progress: Double = 0
    @Published var report: CleanReport?

    var totalWasted: Int64 {
        groups.reduce(0) { $0 + $1.wasted }
    }

    var selectedSize: Int64 {
        groups.flatMap { $0.files }.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        hasScanned = false
        report = nil
        groups = []
        selected = []
        progress = 0
        phase = L("正在收集图片…")
        let token = ScanToken()
        scanToken = token

        let found = await SimilarImageScanner.scan(token: token) { [weak self] value in
            self?.phase = value.phase
            self?.progress = value.ratio
        }
        groups = found

        var defaults: Set<String> = []
        for group in found {
            group.files.dropFirst().forEach { defaults.insert($0.id) }
        }
        selected = defaults
        scanning = false
        hasScanned = true
        progress = 1
        phase = L("扫描完成")
    }

    /// 停止扫描，保留已经找到的分组
    func cancelScan() {
        scanToken?.cancel()
    }

    func isKeeper(_ file: SimilarFile, in group: SimilarGroup) -> Bool {
        group.best.id == file.id
    }

    func toggle(_ file: SimilarFile, in group: SimilarGroup) {
        guard !isKeeper(file, in: group) else { return }
        if selected.contains(file.id) {
            selected.remove(file.id)
        } else {
            selected.insert(file.id)
        }
    }

    func toggleGroup(_ group: SimilarGroup) {
        let ids = Set(group.files.dropFirst().map { $0.id })
        if ids.isSubset(of: selected) {
            selected.subtract(ids)
        } else {
            selected.formUnion(ids)
        }
    }

    func groupSelected(_ group: SimilarGroup) -> Bool {
        let ids = Set(group.files.dropFirst().map { $0.id })
        return !ids.isEmpty && ids.isSubset(of: selected)
    }

    func clearSelection() {
        selected = []
    }

    func clean() async {
        guard !selected.isEmpty else { return }
        let chosen = groups.flatMap { $0.files }.filter { selected.contains($0.id) }
        let entries = chosen.map {
            ScanEntry(url: $0.url, size: $0.size, modified: $0.modified, isDirectory: false)
        }
        let report = await Cleaner.trash(entries)
        self.report = report
        // 试运行只列结果，不动列表、不写历史
        guard !report.preview else { return }

        let removed = Set(report.removed)
        var updated: [SimilarGroup] = []
        for group in groups {
            let remain = group.files.filter { !removed.contains($0.url.path) }
            if remain.count > 1 {
                updated.append(SimilarGroup(id: group.id, files: remain))
            }
        }
        groups = updated
        selected = []

        HistoryStore.shared.append(ActivityRecord(
            kind: .duplicates,
            title: L("清理相似图片"),
            detail: L("移除 {0} 张，失败 {1} 项", [String(describing: (report.removedCount)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removedCount
        ))
    }
}

// MARK: - 视图

struct SimilarImagesView: View {
    @StateObject private var model = SimilarImagesModel()
    @EnvironmentObject private var state: AppState
    @State private var cleaning = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            content
            footer
        }
        .task {
            if !model.hasScanned { await model.scan() }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("相似图片"))
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("用图像特征找出连拍与重复照片，每组自动保留最清晰的一张"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            ScanButton(
                scanning: model.scanning,
                start: { Task { await model.scan() } },
                stop: { model.cancelScan() }
            )
        }
        .padding(.horizontal, 26)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private var content: some View {
        if model.scanning && model.groups.isEmpty {
            VStack(spacing: 14) {
                ProgressView().controlSize(.small)
                Text(model.phase)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
                MeterBar(value: model.progress, height: 5)
                    .frame(width: 260)
                Text(L("最多分析 600 张图片，特征比对在本地完成"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.hasScanned && model.groups.isEmpty {
            EmptyHint(symbol: "photo.on.rectangle.angled",
                      title: L("没有发现相似图片"),
                      detail: L("照片都已经各具特色，或者图片数量少于两张"))
        } else {
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(model.groups) { group in
                        groupCard(group)
                    }
                }
                .padding(20)
            }
        }
    }

    private func groupCard(_ group: SimilarGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Button {
                    model.toggleGroup(group)
                } label: {
                    Image(systemName: model.groupSelected(group) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundStyle(model.groupSelected(group) ? Theme.accent : Theme.textFaint)
                }
                .buttonStyle(.plain)

                Text(L("{0} 张相似图片", [String(describing: (group.files.count))]))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Tag(text: L("可回收 {0}", [String(describing: (Format.bytes(group.wasted)))]), color: Theme.accent)
                Spacer()
                Text(L("每组保留 1 张"))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(group.files) { file in
                        imageCard(file, group: group)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .card(padding: 14, radius: 16)
    }

    private func imageCard(_ file: SimilarFile, group: SimilarGroup) -> some View {
        let keeper = model.isKeeper(file, in: group)
        let isSelected = model.selected.contains(file.id)

        return VStack(spacing: 5) {
            ZStack(alignment: .topLeading) {
                LocalThumb(url: file.url)
                    .frame(width: 138, height: 100)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                HStack(spacing: 4) {
                    Image(systemName: keeper
                          ? "star.fill"
                          : (isSelected ? "checkmark.circle.fill" : "circle"))
                        .font(.system(size: 12))
                        .foregroundStyle(keeper ? Theme.warn : (isSelected ? Theme.accent : Theme.textDim))
                        .padding(5)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                }
                .padding(6)

                if keeper {
                    Text(L("保留"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Theme.accentGradient))
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? Theme.accent.opacity(0.9) : Theme.stroke,
                                  lineWidth: isSelected ? 1.6 : 1)
            )

            Text(file.name)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 138)

            Text("\(file.width)×\(file.height) · \(Format.bytes(file.size))")
                .font(.system(size: 9))
                .foregroundStyle(Theme.textFaint)
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Theme.surface(0.05) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.toggle(file, in: group)
        }
        .contextMenu {
            Button(L("在访达中显示")) { state.reveal(file.url) }
            if !keeper {
                Button(isSelected ? L("取消选择") : L("选择删除")) {
                    model.toggle(file, in: group)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let report = model.report {
                Text(L("{0}，失败 {1} 项", [String(describing: (report.freedSummary)), String(describing: (report.failures.count))]))
                    .font(.system(size: 11))
                    .foregroundStyle(report.failures.isEmpty ? Theme.accent : Theme.warn)
            } else {
                Text(L("共 {0} 组 · 可回收 {1}", [String(describing: (Format.count(model.groups.count))), String(describing: (Format.bytes(model.totalWasted)))])
                     + (model.selected.isEmpty ? "" : L(" · 已选 {0}", [String(describing: (Format.bytes(model.selectedSize)))])))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            if !model.selected.isEmpty {
                Button(L("取消选择")) { model.clearSelection() }
                    .buttonStyle(GhostButtonStyle(compact: true))
            }
            Button {
                cleaning = true
                Task {
                    await model.clean()
                    state.refreshDisk()
                    if let report = model.report {
                        state.showToast(report.freedSummary)
                    }
                    cleaning = false
                }
            } label: {
                Label(cleaning ? L("正在移除…") : L("移除所选图片"), systemImage: "trash")
            }
            .buttonStyle(PrimaryButtonStyle(compact: true))
            .disabled(model.selected.isEmpty || cleaning)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }
}

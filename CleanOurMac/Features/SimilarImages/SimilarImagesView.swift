import SwiftUI
import AppKit
import ImageIO

// MARK: - 缩略图缓存

final class ThumbCache {
    static let shared = ThumbCache()

    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    func cached(_ url: URL) -> NSImage? {
        cache.object(forKey: url.path as NSString)
    }

    func load(_ url: URL, maxPixel: Int = 240) -> NSImage? {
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
        cache.setObject(image, forKey: url.path as NSString, cost: maxPixel * maxPixel * 4)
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
    /// 分组 ID -> 用户指定的保留图片路径；未指定时使用推荐版本
    private var keepers: [String: String] = [:]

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
        // 不默认勾选任何图片：由用户确认并选择要删除的副本
        selected = []
        keepers = keepers.filter { key, _ in found.contains { $0.id == key } }
        scanning = false
        hasScanned = true
        if token.isCancelled {
            phase = L("已停止扫描，结果可能不完整")
        } else {
            progress = 1
            phase = L("扫描完成")
        }
    }

    /// 停止扫描，保留已经找到的分组
    func cancelScan() {
        scanToken?.cancel()
    }

    /// 当前分组的保留项：优先用户指定，否则使用推荐版本
    func keeper(of group: SimilarGroup) -> SimilarFile {
        if let path = keepers[group.id], let match = group.files.first(where: { $0.url.path == path }) {
            return match
        }
        return group.best
    }

    func isKeeper(_ file: SimilarFile, in group: SimilarGroup) -> Bool {
        keeper(of: group).id == file.id
    }

    /// 切换某组的保留项：新保留项自动取消勾选，原保留项恢复为可勾选
    func setKeeper(_ file: SimilarFile, in group: SimilarGroup) {
        keepers[group.id] = file.url.path
        selected.remove(file.id)
    }

    func toggle(_ file: SimilarFile, in group: SimilarGroup) {
        guard !isKeeper(file, in: group) else { return }
        if selected.contains(file.id) {
            selected.remove(file.id)
        } else {
            selected.insert(file.id)
        }
    }

    private func selectableIDs(in group: SimilarGroup) -> Set<String> {
        let keep = keeper(of: group).id
        return Set(group.files.filter { $0.id != keep }.map { $0.id })
    }

    func toggleGroup(_ group: SimilarGroup) {
        let ids = selectableIDs(in: group)
        if ids.isSubset(of: selected) {
            selected.subtract(ids)
        } else {
            selected.formUnion(ids)
        }
    }

    func groupSelected(_ group: SimilarGroup) -> Bool {
        let ids = selectableIDs(in: group)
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
            kind: .similarImages,
            title: L("清理相似图片"),
            detail: L("移除 {0} 张，失败 {1} 项", [String(describing: (report.removedCount)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removedCount,
            restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
        ))
    }
}

// MARK: - 视图

enum SimilarSourceMode: String, Hashable {
    case files, photos
}

struct SimilarImagesView: View {
    @StateObject private var model = SimilarImagesModel()
    @EnvironmentObject private var state: AppState
    @ObservedObject private var prefs = Preferences.shared
    @State private var cleaning = false
    @State private var pendingConfirm: CleanConfirmRequest?
    @State private var mode: SimilarSourceMode = .files

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            if mode == .files {
                content
                footer
            } else {
                PhotoSimilarView()
            }
        }
        .task {
            if !model.hasScanned { await model.scan() }
        }
        .cleanConfirm($pendingConfirm)
    }

    private func requestClean() {
        guard !model.selected.isEmpty, !cleaning else { return }
        let execute = { runClean() }
        guard prefs.confirmBeforeClean else {
            execute()
            return
        }
        pendingConfirm = CleanConfirmRequest(
            title: L("确认移除选中的相似图片？"),
            message: L("将移除 {0} 张图片，约 {1}，每组会保留一张。", [String(describing: (model.selected.count)), String(describing: (Format.bytes(model.selectedSize)))]),
            confirmTitle: L("移除"),
            action: execute
        )
    }

    private func runClean() {
        guard !cleaning else { return }
        cleaning = true
        Task {
            await model.clean()
            state.refreshDisk()
            state.refreshTrash()
            if let report = model.report {
                state.showToast(report.freedSummary, offerEmptyTrash: report.trashedBytes > 0)
            }
            cleaning = false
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
            Picker("", selection: $mode) {
                Text(L("本地文件夹")).tag(SimilarSourceMode.files)
                Text(L("照片图库")).tag(SimilarSourceMode.photos)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)
            if mode == .files {
                ScanButton(
                    scanning: model.scanning,
                    start: { Task { await model.scan() } },
                    stop: { model.cancelScan() }
                )
            }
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
            Button(L("快速查看")) { QuickLookCoordinator.shared.show(file.url) }
            Button(L("在访达中显示")) { state.reveal(file.url) }
            if !keeper {
                Button(L("设为保留")) { model.setKeeper(file, in: group) }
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
                requestClean()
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

// MARK: - 照片图库相似照片

private final class PhotoThumbCache {
    static let shared = PhotoThumbCache()

    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    func cached(_ id: String) -> NSImage? {
        cache.object(forKey: id as NSString)
    }

    func store(_ image: NSImage, for id: String) {
        cache.setObject(image, forKey: id as NSString, cost: 240 * 240 * 4)
    }
}

private struct PhotoThumb: View {
    let assetID: String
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
        .task(id: assetID) {
            if let cached = PhotoThumbCache.shared.cached(assetID) {
                image = cached
                return
            }
            let loaded = await PhotoLibraryScanner.loadThumbnail(
                for: assetID, targetSize: CGSize(width: 300, height: 300)
            )
            if let loaded {
                PhotoThumbCache.shared.store(loaded, for: assetID)
                image = loaded
            }
        }
    }
}

private struct PhotoLargePreview: View {
    let assetID: String
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Theme.card
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: 560, height: 380)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .task(id: assetID) {
            image = await PhotoLibraryScanner.loadThumbnail(
                for: assetID, targetSize: CGSize(width: 1200, height: 1200)
            )
        }
    }
}

@MainActor
final class PhotoSimilarModel: ObservableObject {
    @Published var groups: [PhotoSimilarGroup] = []
    @Published var selected: Set<String> = []
    @Published var scanning = false
    @Published var hasScanned = false
    @Published var progress: Double = 0
    @Published var phase = ""
    @Published var accessDenied = false
    @Published var deleting = false

    private var keepers: [String: String] = [:]
    private var scanToken: ScanToken?

    deinit {
        scanToken?.cancel()
    }

    var selectedCount: Int { selected.count }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        hasScanned = false
        selected = []
        progress = 0
        phase = L("正在请求照片访问权限…")

        let status = await PhotoLibraryScanner.requestAuthorization()
        guard status == .authorized || status == .limited else {
            accessDenied = status == .denied || status == .restricted
            scanning = false
            hasScanned = true
            phase = ""
            return
        }
        accessDenied = false
        phase = L("正在读取照片图库…")

        let token = ScanToken()
        scanToken = token
        let found = await PhotoLibraryScanner.scan(token: token) { [weak self] ratio in
            self?.progress = ratio
        }
        groups = found
        selected = []
        keepers = [:]
        scanning = false
        hasScanned = true
        if token.isCancelled {
            phase = L("已停止扫描，结果可能不完整")
        } else {
            progress = 1
            phase = L("扫描完成")
        }
    }

    func cancelScan() {
        scanToken?.cancel()
    }

    // MARK: - 选择与保留项

    func keeper(of group: PhotoSimilarGroup) -> PhotoAssetItem {
        if let id = keepers[group.id], let match = group.assets.first(where: { $0.id == id }) {
            return match
        }
        return group.best
    }

    func isKeeper(_ asset: PhotoAssetItem, in group: PhotoSimilarGroup) -> Bool {
        keeper(of: group).id == asset.id
    }

    func setKeeper(_ asset: PhotoAssetItem, in group: PhotoSimilarGroup) {
        keepers[group.id] = asset.id
        selected.remove(asset.id)
    }

    func toggle(_ asset: PhotoAssetItem, in group: PhotoSimilarGroup) {
        guard !isKeeper(asset, in: group) else { return }
        if selected.contains(asset.id) {
            selected.remove(asset.id)
        } else {
            selected.insert(asset.id)
        }
    }

    private func selectableIDs(in group: PhotoSimilarGroup) -> Set<String> {
        let keep = keeper(of: group).id
        return Set(group.assets.filter { $0.id != keep }.map(\.id))
    }

    func toggleGroup(_ group: PhotoSimilarGroup) {
        let ids = selectableIDs(in: group)
        if ids.isSubset(of: selected) {
            selected.subtract(ids)
        } else {
            selected.formUnion(ids)
        }
    }

    func groupSelected(_ group: PhotoSimilarGroup) -> Bool {
        let ids = selectableIDs(in: group)
        return !ids.isEmpty && ids.isSubset(of: selected)
    }

    func clearSelection() {
        selected = []
    }

    // MARK: - 删除

    /// 删除所选照片（由系统确认后移入「最近删除」）
    func deleteSelected() async -> (ok: Bool, deleted: Int, message: String?) {
        guard !selected.isEmpty, !deleting else { return (true, 0, nil) }
        deleting = true
        let ids = Array(selected)
        let result = await PhotoLibraryScanner.delete(assetIDs: ids)
        deleting = false
        guard result.ok else {
            return (false, 0, result.message)
        }
        let removed = Set(ids)
        var updated: [PhotoSimilarGroup] = []
        for group in groups {
            let remain = group.assets.filter { !removed.contains($0.id) }
            if remain.count > 1 {
                updated.append(PhotoSimilarGroup(id: group.id, assets: remain))
            }
        }
        groups = updated
        selected = []
        return (true, ids.count, nil)
    }
}

struct PhotoSimilarView: View {
    @StateObject private var model = PhotoSimilarModel()
    @EnvironmentObject private var state: AppState
    @ObservedObject private var prefs = Preferences.shared
    @State private var pendingConfirm: CleanConfirmRequest?
    @State private var previewAsset: PhotoAssetItem?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(Theme.stroke)
            content
            footer
        }
        .cleanConfirm($pendingConfirm)
        .sheet(item: $previewAsset) { asset in
            photoPreviewSheet(asset)
        }
    }

    private func photoPreviewSheet(_ asset: PhotoAssetItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(asset.created.map { Format.date($0) } ?? L("未知时间"))
                        .font(.display(14, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text("\(asset.width)×\(asset.height)")
                        .font(.numeric(10.5))
                        .foregroundStyle(Theme.textFaint)
                }
                Spacer()
                Button(L("关闭")) { previewAsset = nil }
                    .buttonStyle(GhostButtonStyle(compact: true))
            }
            PhotoLargePreview(assetID: asset.id)
        }
        .padding(18)
        .background(Theme.background)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Text(L("扫描「照片」App 图库，用本地特征比对找出相似照片；删除会先移入「最近删除」"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textFaint)
            Spacer()
            if model.scanning {
                Button {
                    model.cancelScan()
                } label: {
                    Label(L("停止"), systemImage: "stop.fill")
                }
                .buttonStyle(GhostButtonStyle(compact: true))
                .help(L("停止扫描，保留已经找到的结果"))
            } else {
                Button {
                    Task { await model.scan() }
                } label: {
                    Label(model.hasScanned ? L("重新扫描") : L("扫描照片图库"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var content: some View {
        if model.scanning && model.groups.isEmpty {
            VStack(spacing: 14) {
                ProgressView().controlSize(.small)
                Text(model.phase.isEmpty ? L("正在分析照片图库…") : model.phase)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
                MeterBar(value: model.progress, height: 5)
                    .frame(width: 260)
                Text(L("最多分析 800 张照片，特征比对全部在本地完成"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.accessDenied {
            VStack(spacing: 12) {
                EmptyHint(symbol: "lock.shield",
                          title: L("无法访问照片图库"),
                          detail: L("请在系统设置 › 隐私与安全性 › 照片中允许 CleanOurMac 访问"))
                Button(L("打开系统设置")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.hasScanned {
            EmptyHint(symbol: "photo.stack",
                      title: L("扫描照片图库中的相似照片"),
                      detail: L("点击右上角「扫描照片图库」开始，首次使用需要授权访问照片"))
        } else if model.groups.isEmpty {
            EmptyHint(symbol: "photo.on.rectangle.angled",
                      title: L("没有发现相似照片"),
                      detail: L("照片图库里的照片各具特色，或者数量少于两张"))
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

    private func groupCard(_ group: PhotoSimilarGroup) -> some View {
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

                Text(L("{0} 张相似照片", [String(describing: (group.assets.count))]))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Tag(text: L("每组保留 1 张"), color: Theme.textFaint)
                Spacer()
                if group.wastedCount > 0 {
                    Tag(text: L("可整理 {0} 张", [String(describing: (group.wastedCount))]), color: Theme.accent)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(group.assets) { asset in
                        assetCard(asset, group: group)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .card(padding: 14, radius: 16)
    }

    private func assetCard(_ asset: PhotoAssetItem, group: PhotoSimilarGroup) -> some View {
        let keeper = model.isKeeper(asset, in: group)
        let isSelected = model.selected.contains(asset.id)

        return VStack(spacing: 5) {
            ZStack(alignment: .topLeading) {
                PhotoThumb(assetID: asset.id)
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

            Text(asset.created.map { Format.date($0) } ?? L("未知时间"))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
                .frame(width: 138)

            Text("\(asset.width)×\(asset.height)")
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
            model.toggle(asset, in: group)
        }
        .contextMenu {
            Button(L("查看大图")) { previewAsset = asset }
            if !keeper {
                Button(L("设为保留")) { model.setKeeper(asset, in: group) }
                Button(isSelected ? L("取消选择") : L("选择删除")) {
                    model.toggle(asset, in: group)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if model.scanning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("\(Int(min(1, max(0, model.progress)) * 100))% · \(model.phase)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textDim)
                }
            } else if model.accessDenied {
                Text(L("未获得照片图库访问权限"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.warn)
            } else {
                Text(L("共 {0} 组 · 已选 {1} 张", [String(describing: (model.groups.count)), String(describing: (model.selectedCount))]))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            if !model.selected.isEmpty {
                Button(L("取消选择")) { model.clearSelection() }
                    .buttonStyle(GhostButtonStyle(compact: true))
            }
            Button {
                requestDelete()
            } label: {
                Label(model.deleting ? L("正在删除…") : L("删除所选照片"), systemImage: "trash")
            }
            .buttonStyle(PrimaryButtonStyle(compact: true))
            .disabled(model.selected.isEmpty || model.deleting || model.scanning)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    private func requestDelete() {
        guard !model.selected.isEmpty, !model.deleting else { return }
        if Preferences.shared.previewOnly {
            state.showToast(L("试运行：不会实际删除照片"))
            return
        }
        let execute: () -> Void = {
            Task {
                let outcome = await model.deleteSelected()
                if outcome.ok {
                    state.showToast(L("已将 {0} 张照片移入「最近删除」", [String(describing: (outcome.deleted))]))
                } else {
                    state.showToast(outcome.message ?? L("删除失败"))
                }
            }
        }
        guard prefs.confirmBeforeClean else {
            execute()
            return
        }
        pendingConfirm = CleanConfirmRequest(
            title: L("删除选中的 {0} 张照片？", [String(describing: (model.selectedCount))]),
            message: L("照片会移入照片 App 的「最近删除」，30 天内可从那里恢复。"),
            confirmTitle: L("删除"),
            action: execute
        )
    }
}

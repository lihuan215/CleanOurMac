import SwiftUI
import AppKit
import Quartz

/// 大文件 Quick Look 预览
final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLookCoordinator()
    private var fileURL: URL?

    func show(_ url: URL) {
        fileURL = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.currentPreviewItemIndex = 0
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        fileURL == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        fileURL.map { $0 as NSURL }
    }
}

@MainActor
final class LargeFilesModel: ObservableObject {
    enum SortMode: String, CaseIterable, Identifiable {
        case size, modified, name

        var id: String { rawValue }

        var title: String {
            switch self {
            case .size: return L("按体积")
            case .modified: return L("按修改时间")
            case .name: return L("按名称")
            }
        }
    }

    /// 「旧文件」的判定：超过 180 天未修改或访问
    static let oldCutoffDays = 180

    private var scanToken: ScanToken?

    deinit {
        // 视图被淘汰时取消仍在跑的后台扫描
        scanToken?.cancel()
    }

    @Published var files: [LargeFile] = []
    @Published var selected: Set<String> = []
    @Published var threshold: LargeFileScanner.Threshold = .medium
    @Published var scanning = false
    @Published var hasScanned = false
    @Published var progress: Double = 0
    @Published var report: CleanReport?
    /// 扫描结果是否可能不完整（权限不足、条目上限或中途取消）
    @Published var incomplete = false
    @Published var sort: SortMode = .size
    @Published var query = ""
    @Published var categoryFilter: LargeFile.Category?
    @Published var oldOnly = false
    /// 用户自定义的扫描目录（桌面、下载等默认目录或外接卷）；nil 表示使用默认目录
    @Published var customRoots: [URL]?

    var scanRoots: [URL] {
        customRoots ?? LargeFileScanner.defaultRoots
    }

    var scopeLabel: String {
        guard let customRoots, !customRoots.isEmpty else { return L("默认目录") }
        if customRoots.count == 1 {
            return customRoots[0].lastPathComponent
        }
        return L("已选 {0} 个目录", [String(describing: (customRoots.count))])
    }

    var selectedFiles: [LargeFile] {
        files.filter { selected.contains($0.id) }
    }

    var selectedSize: Int64 {
        selectedFiles.reduce(0) { $0 + $1.size }
    }

    var totalSize: Int64 {
        files.reduce(0) { $0 + $1.size }
    }

    /// 按搜索、分类与「旧文件」条件过滤并排序后的列表
    var visibleFiles: [LargeFile] {
        let cutoff = Date().addingTimeInterval(-Double(Self.oldCutoffDays) * 24 * 3600)
        let filtered = files.filter { file in
            if let categoryFilter, file.category != categoryFilter { return false }
            if oldOnly {
                let lastTouched = max(file.modified ?? .distantPast, file.lastAccessed ?? .distantPast)
                if lastTouched > cutoff { return false }
            }
            if !query.isEmpty {
                return file.name.localizedCaseInsensitiveContains(query)
                    || file.url.path.localizedCaseInsensitiveContains(query)
            }
            return true
        }
        switch sort {
        case .size:
            return filtered.sorted { $0.size > $1.size }
        case .modified:
            return filtered.sorted {
                ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast)
            }
        case .name:
            return filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// 按分类汇总，保持固定顺序
    var sections: [(category: LargeFile.Category, files: [LargeFile])] {
        let visible = visibleFiles
        return LargeFile.Category.allCases.compactMap { category in
            let items = visible.filter { $0.category == category }
            return items.isEmpty ? nil : (category, items)
        }
    }

    func count(of category: LargeFile.Category?) -> Int {
        guard let category else { return files.count }
        return files.filter { $0.category == category }.count
    }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        hasScanned = false
        report = nil
        progress = 0
        selected = []
        incomplete = false
        let token = ScanToken()
        scanToken = token

        let result = await LargeFileScanner.scan(threshold: threshold.rawValue, roots: scanRoots, token: token) { [weak self] ratio in
            self?.progress = ratio
        }
        files = result.files
        incomplete = result.incomplete || token.isCancelled
        scanning = false
        hasScanned = true
        progress = 1
    }

    /// 停止扫描，保留已经找到的文件
    func cancelScan() {
        scanToken?.cancel()
    }

    func toggle(_ file: LargeFile) {
        if selected.contains(file.id) {
            selected.remove(file.id)
        } else {
            selected.insert(file.id)
        }
    }

    func toggleSection(_ section: (category: LargeFile.Category, files: [LargeFile])) {
        let ids = Set(section.files.map { $0.id })
        if ids.isSubset(of: selected) {
            selected.subtract(ids)
        } else {
            selected.formUnion(ids)
        }
    }

    func clearSelection() {
        selected = []
    }

    func clean() async {
        let chosen = selectedFiles
        guard !chosen.isEmpty else { return }
        let entries = chosen.map {
            ScanEntry(url: $0.url, size: $0.size, modified: $0.modified, isDirectory: false)
        }
        let report = await Cleaner.trash(entries)
        self.report = report
        guard !report.preview else { return }

        let removed = Set(report.removed)
        files.removeAll { removed.contains($0.url.path) }
        selected = []

        HistoryStore.shared.append(ActivityRecord(
            kind: .largeFiles,
            title: L("清理大文件"),
            detail: L("移除 {0} 个文件，失败 {1} 项", [String(describing: (report.removedCount)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removedCount,
            restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
        ))
    }
}

struct LargeFilesView: View {
    @StateObject private var model = LargeFilesModel()
    @EnvironmentObject private var state: AppState
    @ObservedObject private var prefs = Preferences.shared
    @State private var cleaning = false
    @State private var pendingConfirm: CleanConfirmRequest?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            if model.hasScanned && !model.scanning && !model.files.isEmpty {
                filterBar
            }
            content
            footer
        }
        .task {
            if !model.hasScanned { await model.scan() }
        }
        .cleanConfirm($pendingConfirm)
    }

    private var filterBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textFaint)
                    TextField(L("搜索文件名或路径"), text: $model.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.text)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surface(0.05)))
                .frame(maxWidth: 240)

                HStack(spacing: 4) {
                    ForEach(LargeFilesModel.SortMode.allCases) { mode in
                        Button {
                            model.sort = mode
                        } label: {
                            Text(mode.title)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(model.sort == mode ? .white : Theme.textDim)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(model.sort == mode
                                                   ? AnyShapeStyle(Theme.accentGradient)
                                                   : AnyShapeStyle(Theme.surface(0.05)))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Toggle(L("仅看旧文件"), isOn: $model.oldOnly)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textDim)
                    .help(L("筛选超过 {0} 天未修改或访问的文件", [String(describing: (LargeFilesModel.oldCutoffDays))]))

                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                categoryChip(nil, title: L("全部"))
                ForEach(LargeFile.Category.allCases) { category in
                    if model.count(of: category) > 0 {
                        categoryChip(category, title: category.title)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 10)
        .background(Theme.surface(0.02))
    }

    private func categoryChip(_ category: LargeFile.Category?, title: String) -> some View {
        let active = model.categoryFilter == category
        return Button {
            model.categoryFilter = category
        } label: {
            Text("\(title) · \(model.count(of: category))")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(active ? .white : Theme.textDim)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(active
                                   ? AnyShapeStyle(Theme.accentGradient)
                                   : AnyShapeStyle(Theme.surface(0.05)))
                )
        }
        .buttonStyle(.plain)
    }

    private func requestClean() {
        guard !model.selectedFiles.isEmpty, !cleaning else { return }
        let execute = { runClean() }
        guard prefs.confirmBeforeClean else {
            execute()
            return
        }
        pendingConfirm = CleanConfirmRequest(
            title: L("确认移除选中的大文件？"),
            message: L("将移除 {0} 个文件，约 {1}，移到废纸篓后可从活动记录放回原处。", [String(describing: (model.selectedFiles.count)), String(describing: (Format.bytes(model.selectedSize)))]),
            confirmTitle: L("移到废纸篓"),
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("大文件"))
                        .font(.display(26, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(L("扫描桌面、下载、文稿与媒体目录，按体积排序找出空间黑洞"))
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

            HStack(spacing: 10) {
                Button {
                    chooseScanRoots()
                } label: {
                    Label(model.scopeLabel, systemImage: "folder")
                        .lineLimit(1)
                }
                .buttonStyle(GhostButtonStyle(compact: true))
                .help(L("选择要扫描的目录，支持外接磁盘"))
                if model.customRoots != nil {
                    Button(L("恢复默认")) {
                        model.customRoots = nil
                        Task { await model.scan() }
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                }

                HStack(spacing: 8) {
                    ForEach(LargeFileScanner.Threshold.allCases) { item in
                        thresholdChip(item)
                    }
                }
                .padding(3)
                .background(Capsule().fill(Theme.surface(0.055)))

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }

    private func chooseScanRoots() {
        let panel = NSOpenPanel()
        panel.title = L("选择要扫描的目录")
        panel.prompt = L("扫描")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        model.customRoots = panel.urls
        Task { await model.scan() }
    }

    private func thresholdChip(_ item: LargeFileScanner.Threshold) -> some View {
        Button {
            guard !model.scanning, model.threshold != item else { return }
            model.threshold = item
            Task { await model.scan() }
        } label: {
            Text("≥ \(item.title)")
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .foregroundStyle(model.threshold == item ? .white : Theme.textDim)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(model.threshold == item
                                   ? AnyShapeStyle(Theme.accentGradient)
                                   : AnyShapeStyle(Color.clear))
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var content: some View {
        if model.scanning && model.files.isEmpty {
            scanningState
        } else if model.hasScanned && model.files.isEmpty {
            if model.incomplete {
                EmptyHint(symbol: "exclamationmark.triangle",
                          title: L("未能完整扫描所选目录"),
                          detail: L("请检查完全磁盘访问权限后重新扫描"))
            } else {
                EmptyHint(symbol: "externaldrive",
                          title: L("没有超过 {0} 的文件", [String(describing: (model.threshold.title))]),
                          detail: L("试试降低体积阈值，或者你的磁盘保持得很干净"))
            }
        } else if model.visibleFiles.isEmpty {
            EmptyHint(symbol: "line.3.horizontal.decrease.circle",
                      title: L("没有符合筛选条件的文件"),
                      detail: L("调整搜索关键词、类型或关闭「仅看旧文件」后再试"))
        } else {
            VStack(spacing: 0) {
                if model.incomplete {
                    incompleteBanner
                }
                summary
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(model.sections, id: \.category.id) { section in
                            sectionView(section)
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    private var incompleteBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.warn)
            Text(L("部分目录因权限不足或条目过多未能完整扫描，结果可能不完整"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textDim)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.warn.opacity(0.10)))
        .padding(.horizontal, 22)
        .padding(.top, 8)
    }

    private var scanningState: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.small)
            Text(L("正在扫描大文件…"))
                .font(.system(size: 12))
                .foregroundStyle(Theme.textDim)
            MeterBar(value: model.progress, height: 5)
                .frame(width: 240)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var summary: some View {
        HStack(spacing: 18) {
            IconBadge(symbol: "externaldrive.fill", size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("{0} 个大文件 · 共 {1}", [String(describing: (Format.count(model.files.count))), String(describing: (Format.bytes(model.totalSize)))]))
                    .font(.display(15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(model.visibleFiles.count == model.files.count
                 ? L("移除的文件会先放进废纸篓，可以随时恢复")
                 : L("已筛选 {0} / {1} 个文件 · 移除的文件会先放进废纸篓", [String(describing: (model.visibleFiles.count)), String(describing: (model.files.count))]))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            if !model.selected.isEmpty {
                Text(L("已选 {0} 项 · {1}", [String(describing: (Format.count(model.selected.count))), String(describing: (Format.bytes(model.selectedSize)))]))
                    .font(.numeric(11.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
    }

    private func sectionView(_ section: (category: LargeFile.Category, files: [LargeFile])) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    model.toggleSection(section)
                } label: {
                    Image(systemName: selected(section) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 12.5))
                        .foregroundStyle(selected(section) ? Theme.accent : Theme.textFaint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(L("{0} {1} 分类", [String(describing: (selected(section) ? L("取消选择") : L("选择"))), String(describing: (section.category.title))])))

                Image(systemName: section.category.icon)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textDim)
                Text(section.category.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textDim)
                Text(L("{0} 项 · {1}", [String(describing: (section.files.count)), String(describing: (Format.bytes(section.files.reduce(0) { $0 + $1.size })))]))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
                Spacer()
            }
            .padding(.horizontal, 4)

            VStack(spacing: 1) {
                ForEach(section.files) { file in
                    fileRow(file)
                }
            }
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
        }
    }

    private func selected(_ section: (category: LargeFile.Category, files: [LargeFile])) -> Bool {
        !section.files.isEmpty && section.files.allSatisfy { model.selected.contains($0.id) }
    }

    private func fileRow(_ file: LargeFile) -> some View {
        HStack(spacing: 10) {
            Button {
                model.toggle(file)
            } label: {
                Image(systemName: model.selected.contains(file.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(model.selected.contains(file.id) ? Theme.accent : Theme.textFaint)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(model.selected.contains(file.id) ? L("取消选择 {0}", [String(describing: (file.name))]) : L("选择 {0}", [String(describing: (file.name))])))

            AppIcon(url: file.url, size: 24)

            VStack(alignment: .leading, spacing: 1) {
                Text(file.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(file.url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .contentShape(Rectangle())
            .onTapGesture { model.toggle(file) }

            Spacer(minLength: 8)

            Text(Format.date(file.modified))
                .font(.system(size: 9.5))
                .foregroundStyle(Theme.textFaint)

            Text(Format.bytes(file.size))
                .font(.numeric(11, weight: .semibold))
                .foregroundStyle(Theme.textDim)
                .frame(width: 74, alignment: .trailing)

            Button {
                state.reveal(file.url)
            } label: {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("在访达中显示"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .contextMenu {
            Button(L("快速查看")) { QuickLookCoordinator.shared.show(file.url) }
            Button(L("在访达中显示")) { state.reveal(file.url) }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let report = model.report {
                Text(L("{0}，失败 {1} 项", [String(describing: (report.freedSummary)), String(describing: (report.failures.count))]))
                    .font(.system(size: 11))
                    .foregroundStyle(report.failures.isEmpty ? Theme.accent : Theme.warn)
            } else {
                Text(model.selected.isEmpty ? L("勾选不再需要的文件后统一移除") : L("已选 {0} 项 · {1}", [String(describing: (Format.count(model.selected.count))), String(describing: (Format.bytes(model.selectedSize)))]))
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
                Label(cleaning ? L("正在移除…") : L("移到废纸篓"), systemImage: "trash")
            }
            .buttonStyle(PrimaryButtonStyle(compact: true))
            .disabled(model.selected.isEmpty || cleaning)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }
}

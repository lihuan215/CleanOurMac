import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class SpaceModel: ObservableObject {
    @Published var snapshot: SpaceSnapshot?
    @Published var currentURL: URL = URL(fileURLWithPath: NSHomeDirectory())
    @Published var nodes: [DirNode] = []
    @Published var scanning = false
    @Published var status = ""
    @Published var selectedIDs: Set<String> = []
    @Published var pathStack: [URL] = []
    @Published var cleaning = false
    @Published var lastReport: CleanReport?
    @Published var showLanding = true
    @Published var skipNoise = true
    @Published var scanProgress = SpaceScanProgress()
    @Published var recentScans: [SpaceCacheMeta] = []
    private var scanToken: ScanToken?

    deinit {
        scanToken?.cancel()
    }

    func loadRecent() async {
        let metas = await Task.detached(priority: .utility) {
            SpaceCacheStore.loadIndex()
        }.value
        recentScans = metas
    }

    /// 优先展示上次缓存结果，没有缓存时开始扫描
    func open(_ url: URL) async {
        guard !scanning else { return }
        let target = SpaceScanner.canonical(url)
        if let cached = await Task.detached(priority: .userInitiated, operation: {
            SpaceCacheStore.load(rootURL: target)
        }).value, cached.skipNoise == skipNoise,
           Date().timeIntervalSince(cached.scannedAt) < SpaceCacheStore.maxCacheAge {
            snapshot = cached
            currentURL = target
            pathStack = []
            nodes = SpaceScanner.children(of: target, in: cached)
            selectedIDs = []
            showLanding = false
            status = L("已载入上次扫描结果，点击“重新扫描”更新")
            return
        }
        await start(target)
    }

    func start(_ url: URL) async {
        guard !scanning else { return }
        let target = SpaceScanner.canonical(url)
        scanning = true
        showLanding = false
        snapshot = nil
        nodes = []
        selectedIDs = []
        currentURL = target
        pathStack = []
        status = ""
        scanProgress = SpaceScanProgress()
        let token = ScanToken()
        scanToken = token
        let options = SpaceScanOptions(skipNoise: skipNoise)
        let measured = await Task.detached(priority: .userInitiated) { [weak self] () -> SpaceSnapshot in
            let result = SpaceScanner.measure(root: target, options: options, token: token, progress: { progress in
                Task { @MainActor in
                    guard let self, self.scanning else { return }
                    self.scanProgress = progress
                }
            })
            SpaceCacheStore.save(result)
            return result
        }.value
        snapshot = measured
        currentURL = measured.root
        nodes = SpaceScanner.children(of: measured.root, in: measured)
        scanning = false
        if measured.cancelled {
            status = L("已停止分析，当前只统计了已经遍历到的部分")
        } else if nodes.isEmpty {
            status = L("这个目录里没有可统计的内容")
        } else {
            status = ""
        }
        await loadRecent()
    }

    func cancelScan() {
        scanToken?.cancel()
    }

    func backToLanding() {
        guard !scanning else { return }
        snapshot = nil
        nodes = []
        selectedIDs = []
        pathStack = []
        status = ""
        showLanding = true
    }

    /// 把选中的项目移到废纸篓（目录会连同内容一起移除），支持多选批量清理
    func trashSelectedNodes() async {
        let targets = selectedNodes
        guard !targets.isEmpty, !cleaning else { return }
        cleaning = true
        let entries = targets.map {
            ScanEntry(url: $0.url, size: $0.size, modified: nil, isDirectory: $0.isDirectory)
        }
        let report = await Cleaner.trash(entries)
        cleaning = false
        lastReport = report
        guard !report.preview else { return }
        let removedPaths = Set(report.removed)
        for node in targets where removedPaths.contains(node.url.path) {
            nodes.removeAll { $0.id == node.id }
            selectedIDs.remove(node.id)
            updateSnapshotAfterTrash(size: node.size, composition: node.composition)
        }
        if let updated = snapshot {
            SpaceCacheStore.save(updated)
        }
        guard report.removedCount > 0 else { return }
        HistoryStore.shared.append(ActivityRecord(
            kind: .cleanup,
            title: L("磁盘分析清理"),
            detail: L("移除 {0} 项，失败 {1} 项", [String(describing: (report.removedCount)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removedCount,
            restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
        ))
    }

    private func updateSnapshotAfterTrash(size: Int64, composition: [SpaceCategory: Int64]) {
        guard let current = snapshot, size > 0 else { return }
        var totals = current.totals
        var categories = current.categoryTotals
        var cursor = currentURL
        while true {
            let key = cursor.path
            if let old = totals[key], old > 0 {
                totals[key] = max(0, old - size)
            }
            if var breakdown = categories[key] {
                for (category, amount) in composition {
                    let remaining = max(0, (breakdown[category] ?? 0) - amount)
                    if remaining > 0 {
                        breakdown[category] = remaining
                    } else {
                        breakdown.removeValue(forKey: category)
                    }
                }
                categories[key] = breakdown
            }
            if cursor.path == current.root.path { break }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        snapshot = SpaceSnapshot(root: current.root,
                                 total: max(0, current.total - size),
                                 totals: totals,
                                 categoryTotals: categories,
                                 cancelled: current.cancelled,
                                 scannedFiles: current.scannedFiles,
                                 scannedDirs: current.scannedDirs,
                                 scannedAt: current.scannedAt,
                                 skipNoise: current.skipNoise)
    }

    func drill(into node: DirNode) {
        guard node.isDirectory, let snapshot else { return }
        let target = SpaceScanner.canonical(node.url)
        pathStack.append(currentURL)
        currentURL = target
        nodes = SpaceScanner.children(of: target, in: snapshot)
        selectedIDs = []
    }

    func goBack() {
        guard let previous = pathStack.popLast(), let snapshot else { return }
        currentURL = previous
        nodes = SpaceScanner.children(of: previous, in: snapshot)
        selectedIDs = []
    }

    /// 面包屑跳转
    func jump(to url: URL) {
        let target = SpaceScanner.canonical(url)
        guard let snapshot, target.path.hasPrefix(snapshot.root.path) else { return }
        currentURL = target
        nodes = SpaceScanner.children(of: target, in: snapshot)
        selectedIDs = []
        var ancestors: [URL] = []
        var parent = target.deletingLastPathComponent()
        while parent.path.hasPrefix(snapshot.root.path) {
            ancestors.insert(parent, at: 0)
            if parent.path == snapshot.root.path { break }
            let next = parent.deletingLastPathComponent()
            if next.path == parent.path { break }
            parent = next
        }
        pathStack = ancestors
    }

    var currentTotal: Int64 {
        let key = SpaceScanner.canonical(currentURL).path
        if let total = snapshot?.totals[key], total > 0 { return total }
        return nodes.reduce(0) { $0 + $1.size }
    }

    var currentComposition: [SpaceCategory: Int64] {
        let key = SpaceScanner.canonical(currentURL).path
        let breakdown = snapshot?.categoryTotals[key] ?? [:]
        return breakdown.filter { $0.value > 0 }
    }

    var selectedNodes: [DirNode] {
        nodes.filter { selectedIDs.contains($0.id) }
    }

    var selectedNode: DirNode? {
        selectedNodes.count == 1 ? selectedNodes.first : nil
    }

    var selectedSize: Int64 {
        selectedNodes.reduce(0) { $0 + $1.size }
    }

    /// 点击选中：按住 ⌘ 或 Shift 可多选，再次点击取消
    func select(_ node: DirNode) {
        let add = NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift)
        if add {
            if selectedIDs.contains(node.id) {
                selectedIDs.remove(node.id)
            } else {
                selectedIDs.insert(node.id)
            }
        } else if selectedIDs == [node.id] {
            selectedIDs = []
        } else {
            selectedIDs = [node.id]
        }
    }
}

struct SpaceLensView: View {
    @StateObject private var model = SpaceModel()
    @EnvironmentObject private var state: AppState
    @ObservedObject private var prefs = Preferences.shared
    @State private var pendingConfirm: CleanConfirmRequest?

    private struct QuickTarget: Identifiable {
        let id: String
        let title: String
        let detail: String
        let symbol: String
        let url: URL
    }

    private var quickTargets: [QuickTarget] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return [
            QuickTarget(id: "home", title: L("主目录"), detail: "~", symbol: "house.fill", url: home),
            QuickTarget(id: "downloads", title: L("下载"), detail: "~/Downloads", symbol: "arrow.down.circle.fill",
                        url: home.appendingPathComponent("Downloads")),
            QuickTarget(id: "apps", title: L("应用程序"), detail: "/Applications", symbol: "square.grid.2x2.fill",
                        url: URL(fileURLWithPath: "/Applications")),
            QuickTarget(id: "trash", title: L("废纸篓"), detail: "~/.Trash", symbol: "trash.fill",
                        url: home.appendingPathComponent(".Trash"))
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            if model.scanning {
                scanningView
            } else if model.showLanding && model.snapshot == nil {
                landingView
            } else if model.snapshot == nil || model.nodes.isEmpty {
                emptyView
            } else {
                HStack(spacing: 0) {
                    treemap
                    Divider().overlay(Theme.stroke)
                    sidePanel
                }
            }
        }
        .task {
            state.refreshDisk()
            await model.loadRecent()
        }
        .onChange(of: model.skipNoise) { _, _ in
            guard model.snapshot != nil, !model.scanning else { return }
            let target = model.currentURL
            Task { await model.start(target) }
        }
        .cleanConfirm($pendingConfirm)
    }

    private func requestTrash(_ nodes: [DirNode]) {
        guard !nodes.isEmpty else { return }
        let execute = { runTrash() }
        guard prefs.confirmBeforeClean else {
            execute()
            return
        }
        let homePrefix = NSHomeDirectory() + "/"
        let total = nodes.reduce(0) { $0 + $1.size }
        let hasSystem = nodes.contains { !$0.url.path.hasPrefix(homePrefix) }
        let note = hasSystem
            ? L("系统级项目需要管理员授权并会永久删除，无法从废纸篓恢复。")
            : L("将移到废纸篓，可从活动记录放回原处。")
        let title = nodes.count == 1
            ? L("确认移除「{0}」？", [String(describing: (nodes[0].name))])
            : L("确认移除选中的 {0} 项？", [String(describing: (nodes.count))])
        pendingConfirm = CleanConfirmRequest(
            title: title,
            message: L("约 {0}。{1}", [String(describing: (Format.bytes(total))), String(describing: (note))]),
            confirmTitle: L("移除"),
            action: execute
        )
    }

    private func runTrash() {
        Task {
            await model.trashSelectedNodes()
            state.refreshDisk()
            state.refreshTrash()
            if let report = model.lastReport {
                if let failure = report.failures.first {
                    state.showToast(failure.reason)
                } else if report.skipped > 0 {
                    state.showToast(L("{0} 项位于排除项中，已跳过", [String(describing: (report.skipped))]))
                } else {
                    state.showToast(report.freedSummary, offerEmptyTrash: report.trashedBytes > 0)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("磁盘分析"))
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                if model.showLanding && model.snapshot == nil {
                    Text(L("按目录分析磁盘占用，快速找到最占空间的内容"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textFaint)
                } else {
                    Text(model.currentURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()

            if !model.pathStack.isEmpty {
                Button {
                    model.goBack()
                } label: {
                    Label(L("返回上级"), systemImage: "chevron.left")
                }
                .buttonStyle(GhostButtonStyle())
            }

            if model.snapshot != nil && !model.scanning {
                Button {
                    model.backToLanding()
                } label: {
                    Label(L("快速开始"), systemImage: "house")
                }
                .buttonStyle(GhostButtonStyle())
            }

            if model.snapshot != nil && !model.scanning {
                Button {
                    exportCurrentCSV()
                } label: {
                    Label(L("导出"), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(GhostButtonStyle())
                .help(L("导出当前目录分析结果为 CSV"))
            }

            scanOptionsMenu

            Button {
                chooseDirectory()
            } label: {
                Label(L("选择目录"), systemImage: "folder")
            }
            .buttonStyle(GhostButtonStyle())

            if !(model.showLanding && model.snapshot == nil) {
                ScanButton(
                    scanning: model.scanning,
                    primary: true,
                    start: {
                        let target = model.currentURL
                        Task { await model.start(target) }
                    },
                    stop: { model.cancelScan() }
                )
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }

    private var scanOptionsMenu: some View {
        Menu {
            Toggle(isOn: $model.skipNoise) {
                Label(L("智能跳过系统库和开发缓存"), systemImage: "line.3.horizontal.decrease.circle")
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                Text(L("选项"))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(Theme.surface(0.06)))
            .overlay(Capsule().strokeBorder(Theme.stroke, lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var scanningView: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(L("正在分析 {0}…", [String(describing: (model.currentURL.lastPathComponent))]))
                .font(.display(13))
                .foregroundStyle(Theme.textDim)
            if model.scanProgress.files > 0 || model.scanProgress.directories > 0 {
                Text(L("已扫描 {0} 个文件、{1} 个目录 · {2}", [
                    String(describing: (model.scanProgress.files)),
                    String(describing: (model.scanProgress.directories)),
                    Format.bytes(model.scanProgress.bytes)
                ]))
                .font(.numeric(11))
                .foregroundStyle(Theme.textFaint)
            }
            Text(L("大目录首次分析需要一点时间，可以随时停止"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textFaint)
            Button(L("停止分析")) { model.cancelScan() }
                .buttonStyle(GhostButtonStyle(compact: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var landingView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                capacityCard
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("从哪里开始分析？"))
                        .font(.display(18, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(L("选择一个常用位置，或者自己挑选要分析的目录"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textDim)
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(quickTargets) { target in
                        Button {
                            Task { await model.open(target.url) }
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Theme.accent.opacity(0.16))
                                        .frame(width: 38, height: 38)
                                    Image(systemName: target.symbol)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Theme.accent)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(target.title)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Theme.text)
                                    Text(target.detail)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Theme.textFaint)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Theme.textFaint)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Theme.surface(0.045))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Theme.stroke, lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text(model.skipNoise
                     ? L("当前已开启智能跳过：会跳过 ~/Library、隐藏目录、node_modules、DerivedData 等，可在右上角「选项」里关闭。")
                     : L("当前会扫描隐藏目录、系统库和开发缓存，可在右上角「选项」里重新开启智能跳过。"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)

                if !model.recentScans.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("最近扫描"))
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.textFaint)

                        VStack(spacing: 6) {
                            ForEach(model.recentScans) { meta in
                                Button {
                                    Task { await model.open(meta.rootURL) }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .font(.system(size: 12))
                                            .foregroundStyle(Theme.textDim)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(meta.displayName)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(Theme.text)
                                            Text(meta.rootPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                                .font(.system(size: 10))
                                                .foregroundStyle(Theme.textFaint)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer()
                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text(Format.bytes(meta.total))
                                                .font(.numeric(11, weight: .semibold))
                                                .foregroundStyle(Theme.accent)
                                            Text(meta.scannedAt.formatted(date: .abbreviated, time: .shortened))
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(Theme.textFaint)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Theme.surface(0.035))
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(26)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var capacityCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("磁盘容量"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                Spacer()
                Text(L("已用 {0} · 可用 {1} / 共 {2}", [
                    String(describing: (Format.bytes(state.disk.used))),
                    String(describing: (Format.bytes(state.disk.free))),
                    String(describing: (Format.bytes(state.disk.total)))
                ]))
                .font(.numeric(10.5))
                .foregroundStyle(Theme.textFaint)
            }
            MeterBar(value: state.disk.usedRatio,
                     gradient: state.disk.usedRatio > 0.85 ? Theme.warmGradient : Theme.accentGradient,
                     height: 7,
                     label: L("磁盘容量"))
            Text(L("已用 {0}%", [String(describing: (Int(state.disk.usedRatio * 100)))]))
                .font(.system(size: 10))
                .foregroundStyle(state.disk.usedRatio > 0.85 ? Theme.warn : Theme.textFaint)
        }
        .card(padding: 14, radius: 14)
    }

    private var emptyView: some View {
        VStack(spacing: 10) {
            EmptyHint(symbol: "square.grid.3x3",
                      title: model.status.isEmpty ? L("选择要分析的目录") : model.status,
                      detail: L("点击右上角“选择目录”，或返回快速开始选择常用位置"))
            if model.snapshot != nil {
                Button(L("重新分析")) { Task { await model.start(model.currentURL) } }
                    .buttonStyle(GhostButtonStyle(compact: true))
            }
            Button(L("返回快速开始")) { model.backToLanding() }
                .buttonStyle(GhostButtonStyle(compact: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var breadcrumb: some View {
        let crumbs = model.pathStack + [model.currentURL]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(crumbs.enumerated()), id: \.offset) { index, url in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(Theme.textFaint)
                    }
                    let isCurrent = index == crumbs.count - 1
                    Button {
                        model.jump(to: url)
                    } label: {
                        Text(url.path == "/" ? "/" : url.lastPathComponent)
                            .font(.system(size: 10.5, weight: isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Theme.text : Theme.textDim)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .disabled(isCurrent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
    }

    private var treemap: some View {
        VStack(spacing: 0) {
            breadcrumb
            if !model.status.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                    Text(model.status)
                        .lineLimit(1)
                    Spacer()
                }
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.warn)
                .padding(.horizontal, 16)
                .padding(.top, 6)
            }
            legend
            GeometryReader { geo in
                let padding: CGFloat = 16
                let rect = CGRect(x: padding, y: 8,
                                  width: max(10, geo.size.width - padding * 2),
                                  height: max(10, geo.size.height - padding - 8))
                let nodes = model.nodes
                let rects = TreemapLayout.layout(weights: nodes.map { CGFloat($0.size) }, in: rect)

                ZStack(alignment: .topLeading) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { model.selectedIDs = [] }

                    ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                        let frame = rects[index]
                        BlockView(
                            node: node,
                            color: node.category.color,
                            isSelected: model.selectedIDs.contains(node.id),
                            tileSize: CGSize(width: max(0, frame.width - 2), height: max(0, frame.height - 2))
                        )
                        .frame(width: max(0, frame.width - 2), height: max(0, frame.height - 2))
                        .offset(x: frame.minX + 1, y: frame.minY + 1)
                        .help("\(node.name)\n\(Format.bytes(node.size)) · \(node.category.title)")
                        .onTapGesture {
                            model.select(node)
                        }
                        .onTapGesture(count: 2) {
                            model.drill(into: node)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 图例：只列出当前目录里真实出现的类型
    private var legend: some View {
        let present = SpaceCategory.allCases.filter { category in
            model.nodes.contains { node in
                if node.composition.isEmpty { return node.category == category }
                return (node.composition[category] ?? 0) > 0
            }
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(present, id: \.self) { category in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(category.color)
                            .frame(width: 8, height: 8)
                        Text(category.title)
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.textDim)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
    }

    private var compositionEntries: [(category: SpaceCategory, size: Int64)] {
        let composition = model.currentComposition
        return SpaceCategory.allCases.compactMap { category in
            guard let size = composition[category], size > 0 else { return nil }
            return (category, size)
        }.sorted { $0.size > $1.size }
    }

    private var compositionSection: some View {
        let entries = compositionEntries
        let total = max(model.currentTotal, 1)
        return VStack(alignment: .leading, spacing: 7) {
            Text(L("内容构成"))
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.textFaint)
            if entries.isEmpty {
                Text(L("没有可统计的内容"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            } else {
                GeometryReader { geo in
                    HStack(spacing: 1) {
                        ForEach(Array(entries.enumerated()), id: \.offset) { _, item in
                            Rectangle()
                                .fill(item.category.color.opacity(0.85))
                                .frame(width: max(1, geo.size.width * CGFloat(item.size) / CGFloat(total)))
                        }
                    }
                }
                .frame(height: 8)
                .clipShape(Capsule())

                VStack(spacing: 4) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(item.category.color)
                                .frame(width: 6, height: 6)
                            Text(item.category.title)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.textDim)
                            Spacer()
                            Text(String(format: "%.1f%%", Double(item.size) / Double(total) * 100))
                                .font(.numeric(9.5))
                                .foregroundStyle(Theme.textFaint)
                        }
                    }
                }
            }
        }
    }

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("当前目录"))
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.textFaint)
                Text(model.currentURL.lastPathComponent.isEmpty ? "/" : model.currentURL.lastPathComponent)
                    .font(.display(16, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(Format.bytes(model.currentTotal))
                        .font(.numeric(13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text(L("{0} 项", [String(describing: (model.nodes.count))]))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textFaint)
                }
            }

            Divider().overlay(Theme.stroke)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    compositionSection

                    Divider().overlay(Theme.stroke)

                    Text(L("占用最大的项目"))
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.textFaint)

                    VStack(spacing: 3) {
                        ForEach(Array(model.nodes.prefix(30))) { node in
                            let total = max(model.currentTotal, 1)
                            let percent = Double(node.size) / Double(total) * 100
                            Button {
                                model.select(node)
                            } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(node.category.color)
                                        .frame(width: 7, height: 7)
                                    Text(node.name)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(model.selectedIDs.contains(node.id) ? Theme.text : Theme.textDim)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 6)
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text(Format.bytes(node.size))
                                            .font(.numeric(10.5))
                                            .foregroundStyle(Theme.textDim)
                                        Text(String(format: "%.1f%%", percent))
                                            .font(.numeric(9))
                                            .foregroundStyle(Theme.textFaint)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(model.selectedIDs.contains(node.id) ? Theme.surface(0.08) : .clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .simultaneousGesture(TapGesture(count: 2).onEnded {
                                model.drill(into: node)
                            })
                        }
                    }
                }
            }

            if model.selectedNodes.count > 1 {
                multiSelectionFooter
            } else if let node = model.selectedNode {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Text(node.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(Theme.textFaint)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    HStack(spacing: 6) {
                        Text(Format.bytes(node.size))
                            .font(.numeric(12))
                            .foregroundStyle(Theme.accent)
                        Text(String(format: "%.1f%%", Double(node.size) / Double(max(model.currentTotal, 1)) * 100))
                            .font(.numeric(9.5))
                            .foregroundStyle(Theme.textFaint)
                    }
                    HStack(spacing: 8) {
                        if node.isDirectory {
                            Button {
                                model.drill(into: node)
                            } label: {
                                Text(L("进入"))
                            }
                            .buttonStyle(GhostButtonStyle(compact: true))
                        }
                        Button {
                            state.reveal(node.url)
                        } label: {
                            Text("Finder")
                        }
                        .buttonStyle(GhostButtonStyle(compact: true))
                        Button {
                            requestTrash([node])
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(GhostButtonStyle(compact: true))
                        .disabled(model.cleaning)
                        .help(L("移到废纸篓；系统级项目需管理员授权并永久删除"))
                        .accessibilityLabel(L("移到废纸篓"))
                    }
                }
                .padding(.top, 8)
                .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
            }
        }
        .padding(18)
        .frame(width: 280)
        .background(Theme.backgroundLift.opacity(0.5))
    }

    private var multiSelectionFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("已选 {0} 项", [String(describing: (model.selectedNodes.count))]))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text(L("共 {0} · 按住 ⌘ 点击可继续多选", [String(describing: (Format.bytes(model.selectedSize)))]))
                .font(.system(size: 10))
                .foregroundStyle(Theme.textFaint)
            HStack(spacing: 8) {
                Button(L("清除选择")) { model.selectedIDs = [] }
                    .buttonStyle(GhostButtonStyle(compact: true))
                Button {
                    requestTrash(model.selectedNodes)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(GhostButtonStyle(compact: true))
                .disabled(model.cleaning)
                .help(L("移除所选项目；系统级项目需管理员授权并永久删除"))
                .accessibilityLabel(L("移除所选项目"))
            }
        }
        .padding(.top, 8)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    private func exportCurrentCSV() {
        let panel = NSSavePanel()
        panel.title = L("导出磁盘分析结果")
        let baseName = model.currentURL.lastPathComponent
        panel.nameFieldStringValue = "\(baseName.isEmpty ? "DiskAnalysis" : baseName).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let total = max(model.currentTotal, 1)
        var lines = ["name,path,size_bytes,percent,category,is_directory"]
        for node in model.nodes.sorted(by: { $0.size > $1.size }) {
            let percent = String(format: "%.2f", Double(node.size) / Double(total) * 100)
            let fields = [
                node.name,
                node.url.path,
                String(node.size),
                percent,
                node.category.title,
                node.isDirectory ? "true" : "false"
            ].map(csvEscape)
            lines.append(fields.joined(separator: ","))
        }
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            state.showToast(L("已导出 {0} 项", [String(describing: (model.nodes.count))]))
        } catch {
            state.showToast(L("导出失败：{0}", [String(describing: (error.localizedDescription))]))
        }
    }

    private func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = model.currentURL
        if panel.runModal() == .OK, let url = panel.url {
            Task { await model.start(url) }
        }
    }
}

private struct BlockView: View {
    let node: DirNode
    let color: Color
    let isSelected: Bool
    let tileSize: CGSize

    private var segments: [(SpaceCategory, CGFloat)] {
        let entries = node.composition.filter { $0.value > 0 }.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            let leftIndex = SpaceCategory.allCases.firstIndex(of: lhs.key) ?? 99
            let rightIndex = SpaceCategory.allCases.firstIndex(of: rhs.key) ?? 99
            return leftIndex < rightIndex
        }
        let total = entries.reduce(0) { $0 + $1.value }
        guard total > 0 else { return [(node.category, 1)] }
        return entries.map { ($0.key, CGFloat($0.value) / CGFloat(total)) }
    }

    var body: some View {
        let showName = tileSize.width >= 26 && tileSize.height >= 16
        let showSize = tileSize.width >= 36 && tileSize.height >= 28
        let compact = tileSize.width < 46 || tileSize.height < 34
        let parts = segments

        ZStack(alignment: .topLeading) {
            if parts.count <= 1 {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(
                        LinearGradient(colors: [color.opacity(0.32), color.opacity(0.16)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
            } else {
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                            Rectangle()
                                .fill(part.0.color.opacity(0.34))
                                .frame(height: max(1, geo.size.height * part.1))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(isSelected ? color : color.opacity(0.40), lineWidth: isSelected ? 2 : 1)

            if showName {
                VStack(alignment: .leading, spacing: compact ? 0 : 2) {
                    Text(node.name)
                        .font(.system(size: compact ? 8.5 : 11, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if showSize {
                        Text(Format.bytes(node.size))
                            .font(.numeric(compact ? 7.5 : 9.5))
                            .foregroundStyle(Theme.text.opacity(0.6))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, compact ? 3 : 7)
                .padding(.vertical, compact ? 2 : 5)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .contentShape(Rectangle())
    }
}

import SwiftUI
import AppKit

@MainActor
final class SpaceModel: ObservableObject {
    @Published var snapshot: SpaceSnapshot?
    @Published var currentURL: URL = URL(fileURLWithPath: NSHomeDirectory())
    @Published var nodes: [DirNode] = []
    @Published var scanning = false
    @Published var status = ""
    @Published var selectedID: String?
    @Published var pathStack: [URL] = []
    @Published var cleaning = false
    private var scanToken: ScanToken?

    deinit {
        // 视图被淘汰时取消仍在跑的后台扫描
        scanToken?.cancel()
    }

    func start(_ url: URL) async {
        guard !scanning else { return }
        let target = SpaceScanner.canonical(url)
        scanning = true
        snapshot = nil
        nodes = []
        selectedID = nil
        currentURL = target
        pathStack = []
        status = L("正在统计目录体积…")
        let token = ScanToken()
        scanToken = token
        let measured = await Task.detached(priority: .userInitiated) {
            SpaceScanner.measure(root: target, token: token, progress: { _ in })
        }.value
        snapshot = measured
        nodes = SpaceScanner.children(of: target, in: measured)
        scanning = false
        if measured.cancelled {
            status = L("已停止分析，当前只统计了已经遍历到的部分")
        } else if nodes.isEmpty {
            status = L("这个目录里没有可统计的内容")
        } else {
            status = ""
        }
    }

    /// 停止分析，保留已经统计到的体积
    func cancelScan() {
        scanToken?.cancel()
    }

    /// 把选中的项目移到废纸篓（目录会连同内容一起移除）
    func trashSelected() async {
        guard let node = selectedNode, !cleaning else { return }
        cleaning = true
        let entry = ScanEntry(url: node.url, size: node.size,
                              modified: nil, isDirectory: node.isDirectory)
        let report = await Cleaner.trash([entry])
        cleaning = false
        lastReport = report
        guard !report.preview else { return }
        if report.failures.isEmpty {
            nodes.removeAll { $0.id == node.id }
            selectedID = nil
            updateSnapshotAfterTrash(size: node.size)
        }
    }

    /// 上一次删除的结果，供视图提示
    @Published var lastReport: CleanReport?

    private func updateSnapshotAfterTrash(size: Int64) {
        guard let current = snapshot, size > 0 else { return }
        var totals = current.totals
        var cursor = currentURL
        while true {
            let key = cursor.path
            if let old = totals[key], old > 0 {
                totals[key] = max(0, old - size)
            }
            if cursor.path == current.root.path { break }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        snapshot = SpaceSnapshot(root: current.root,
                                 total: max(0, current.total - size),
                                 totals: totals,
                                 cancelled: current.cancelled)
    }

    func drill(into node: DirNode) {
        guard node.isDirectory, let snapshot else { return }
        let target = SpaceScanner.canonical(node.url)
        pathStack.append(currentURL)
        currentURL = target
        nodes = SpaceScanner.children(of: target, in: snapshot)
        selectedID = nil
    }

    func goBack() {
        guard let previous = pathStack.popLast(), let snapshot else { return }
        currentURL = previous
        nodes = SpaceScanner.children(of: previous, in: snapshot)
        selectedID = nil
    }

    /// 面包屑跳转
    func jump(to url: URL) {
        let target = SpaceScanner.canonical(url)
        guard let snapshot, target.path.hasPrefix(snapshot.root.path) else { return }
        currentURL = target
        nodes = SpaceScanner.children(of: target, in: snapshot)
        selectedID = nil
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

    var selectedNode: DirNode? {
        nodes.first { $0.id == selectedID }
    }
}

struct SpaceLensView: View {
    @StateObject private var model = SpaceModel()
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            if model.scanning {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text(L("正在分析 {0}…", [String(describing: (model.currentURL.lastPathComponent))]))
                        .font(.display(13))
                        .foregroundStyle(Theme.textDim)
                    Text(L("大目录首次分析需要一点时间，可以随时停止"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textFaint)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.snapshot == nil || model.nodes.isEmpty {
                VStack(spacing: 10) {
                    EmptyHint(symbol: "square.grid.3x3",
                              title: model.status.isEmpty ? L("选择要分析的目录") : model.status,
                              detail: L("点击右上角“选择目录”，或从主目录开始"))
                    if model.snapshot != nil {
                        Button(L("重新分析")) { Task { await model.start(model.currentURL) } }
                            .buttonStyle(GhostButtonStyle(compact: true))
                    }
                }
            } else {
                HStack(spacing: 0) {
                    treemap
                    Divider().overlay(Theme.stroke)
                    sidePanel
                }
            }
        }
        .task {
            if model.snapshot == nil { await model.start(URL(fileURLWithPath: NSHomeDirectory())) }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("空间分析"))
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(model.currentURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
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

            Button {
                chooseDirectory()
            } label: {
                Label(L("选择目录"), systemImage: "folder")
            }
            .buttonStyle(GhostButtonStyle())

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
        .padding(.horizontal, 26)
        .padding(.top, 22)
        .padding(.bottom, 16)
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
                    ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                        let frame = rects[index]
                        BlockView(
                            node: node,
                            color: node.category.color,
                            isSelected: model.selectedID == node.id,
                            tileSize: CGSize(width: max(0, frame.width - 2), height: max(0, frame.height - 2))
                        )
                        .frame(width: max(0, frame.width - 2), height: max(0, frame.height - 2))
                        .offset(x: frame.minX + 1, y: frame.minY + 1)
                        .help("\(node.name)\n\(Format.bytes(node.size)) · \(node.category.title)")
                        .onTapGesture {
                            model.selectedID = node.id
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
            model.nodes.contains { $0.category == category }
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

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("当前目录"))
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.textFaint)
                Text(model.currentURL.lastPathComponent.isEmpty ? "/" : model.currentURL.lastPathComponent)
                    .font(.display(16, weight: .bold))
                    .foregroundStyle(Theme.text)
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

            Text(L("占用最大的项目"))
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.textFaint)

            ScrollView {
                VStack(spacing: 3) {
                    ForEach(Array(model.nodes.prefix(30))) { node in
                        let total = max(model.currentTotal, 1)
                        let percent = Double(node.size) / Double(total) * 100
                        Button {
                            model.selectedID = node.id
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(node.category.color)
                                    .frame(width: 7, height: 7)
                                Text(node.name)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(model.selectedID == node.id ? Theme.text : Theme.textDim)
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
                                    .fill(model.selectedID == node.id ? Theme.surface(0.08) : .clear)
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

            Spacer(minLength: 0)

            if let node = model.selectedNode {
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
                            Task {
                                await model.trashSelected()
                                state.refreshDisk()
                                if let report = model.lastReport {
                                    if let failure = report.failures.first {
                                        state.showToast(failure.reason)
                                    } else {
                                        state.showToast(report.freedSummary)
                                    }
                                }
                            }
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

    var body: some View {
        let showName = tileSize.width >= 26 && tileSize.height >= 16
        let showSize = tileSize.width >= 36 && tileSize.height >= 28
        let compact = tileSize.width < 46 || tileSize.height < 34

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(
                    LinearGradient(colors: [color.opacity(0.28), color.opacity(0.14)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(isSelected ? color : color.opacity(0.35), lineWidth: isSelected ? 2 : 1)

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

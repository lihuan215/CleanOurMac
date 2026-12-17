import SwiftUI

@MainActor
final class LargeFilesModel: ObservableObject {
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

    var selectedFiles: [LargeFile] {
        files.filter { selected.contains($0.id) }
    }

    var selectedSize: Int64 {
        selectedFiles.reduce(0) { $0 + $1.size }
    }

    var totalSize: Int64 {
        files.reduce(0) { $0 + $1.size }
    }

    /// 按分类汇总，保持固定顺序
    var sections: [(category: LargeFile.Category, files: [LargeFile])] {
        LargeFile.Category.allCases.compactMap { category in
            let items = files.filter { $0.category == category }
            return items.isEmpty ? nil : (category, items)
        }
    }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        hasScanned = false
        report = nil
        progress = 0
        selected = []
        let token = ScanToken()
        scanToken = token

        let found = await LargeFileScanner.scan(threshold: threshold.rawValue, token: token) { [weak self] ratio in
            self?.progress = ratio
        }
        files = found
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
            itemCount: report.removedCount
        ))
    }
}

struct LargeFilesView: View {
    @StateObject private var model = LargeFilesModel()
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
                Text(L("大文件"))
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("扫描桌面、下载、文稿与媒体目录，按体积排序找出空间黑洞"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()

            HStack(spacing: 8) {
                ForEach(LargeFileScanner.Threshold.allCases) { item in
                    thresholdChip(item)
                }
            }
            .padding(3)
            .background(Capsule().fill(Theme.surface(0.055)))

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
            EmptyHint(symbol: "externaldrive",
                      title: L("没有超过 {0} 的文件", [String(describing: (model.threshold.title))]),
                      detail: L("试试降低体积阈值，或者你的磁盘保持得很干净"))
        } else {
            VStack(spacing: 0) {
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
                Text(L("移除的文件会先放进废纸篓，可以随时恢复"))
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

import SwiftUI

@MainActor
final class DuplicatesModel: ObservableObject {
    private var scanToken: ScanToken?

    deinit {
        // 视图被淘汰时取消仍在跑的后台扫描
        scanToken?.cancel()
    }

    @Published var groups: [DuplicateGroup] = []
    @Published var expanded: Set<String> = []
    @Published var selected: Set<String> = []
    @Published var scanning = false
    @Published var hasScanned = false
    @Published var stage = ""
    @Published var progress: Double = 0
    @Published var report: CleanReport?

    var totalWasted: Int64 {
        groups.reduce(0) { $0 + $1.wasted }
    }

    var selectedSize: Int64 {
        groups.flatMap { $0.files }.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    var selectedCount: Int { selected.count }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        hasScanned = false
        report = nil
        groups = []
        selected = []
        expanded = []
        progress = 0
        stage = L("正在收集文件…")
        let token = ScanToken()
        scanToken = token

        let found = await DuplicateScanner.scan(token: token) { [weak self] value in
            self?.stage = value.stage
            self?.progress = value.ratio
        }
        groups = found

        // 默认勾选每组中除“原始文件”外的副本
        var defaults: Set<String> = []
        for group in found {
            group.files.dropFirst().forEach { defaults.insert($0.id) }
        }
        selected = defaults
        expanded = Set(found.prefix(1).map { $0.id })
        scanning = false
        hasScanned = true
        stage = L("扫描完成")
        progress = 1
    }

    /// 停止扫描，保留已经找到的分组
    func cancelScan() {
        scanToken?.cancel()
    }

    func isSelected(_ file: DuplicateFile) -> Bool {
        selected.contains(file.id)
    }

    func toggle(_ file: DuplicateFile) {
        // 每组第一份作为原始文件保留，不允许勾选删除
        guard file.id != keeperID(of: file) else { return }
        if selected.contains(file.id) {
            selected.remove(file.id)
        } else {
            selected.insert(file.id)
        }
    }

    private func keeperID(of file: DuplicateFile) -> String? {
        groups.first { $0.files.contains(file) }?.files.first?.id
    }

    func groupSelected(_ group: DuplicateGroup) -> Bool {
        let ids = Set(group.files.dropFirst().map { $0.id })
        return !ids.isEmpty && ids.isSubset(of: selected)
    }

    func toggleGroup(_ group: DuplicateGroup) {
        let ids = Set(group.files.dropFirst().map { $0.id })
        if ids.isSubset(of: selected) {
            selected.subtract(ids)
        } else {
            selected.formUnion(ids)
        }
    }

    func toggleExpanded(_ group: DuplicateGroup) {
        if expanded.contains(group.id) {
            expanded.remove(group.id)
        } else {
            expanded.insert(group.id)
        }
    }

    func expandAll() {
        expanded = Set(groups.map { $0.id })
    }

    func collapseAll() {
        expanded = []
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
        var updated: [DuplicateGroup] = []
        for group in groups {
            let remain = group.files.filter { !removed.contains($0.url.path) }
            if remain.count > 1 {
                updated.append(DuplicateGroup(hash: group.hash, size: group.size, files: remain))
            }
        }
        groups = updated
        selected = []
        expanded = expanded.filter { id in groups.contains { $0.id == id } }

        HistoryStore.shared.append(ActivityRecord(
            kind: .duplicates,
            title: L("清理重复文件"),
            detail: L("移除 {0} 个副本，失败 {1} 项", [String(describing: (report.removedCount)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removedCount
        ))
    }
}

struct DuplicatesView: View {
    @StateObject private var model = DuplicatesModel()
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
                Text(L("重复文件"))
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("按体积、首尾片段与完整 SHA-256 逐层比对，只保留每组一份"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            if model.hasScanned && !model.groups.isEmpty {
                Button(model.expanded.isEmpty ? L("展开全部") : L("收起全部")) {
                    if model.expanded.isEmpty { model.expandAll() } else { model.collapseAll() }
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }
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
                Text(model.stage)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
                MeterBar(value: model.progress, height: 5)
                    .frame(width: 260)
                Text(L("文件较多时需要读完整个文件才能确认内容一致"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.hasScanned && model.groups.isEmpty {
            EmptyHint(symbol: "doc.on.doc", title: L("没有发现重复文件"), detail: L("相同内容只保留一份，磁盘很整洁"))
        } else {
            VStack(spacing: 0) {
                summary
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(model.groups) { group in
                            groupCard(group)
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    private var summary: some View {
        HStack(spacing: 18) {
            IconBadge(symbol: "doc.on.doc", size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("{0} 组重复文件 · 可回收 {1}", [String(describing: (Format.count(model.groups.count))), String(describing: (Format.bytes(model.totalWasted)))]))
                    .font(.display(15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(L("每组的原始文件会自动保留，只删除多出来的副本"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            if model.selectedCount > 0 {
                Text(L("已选 {0} 份 · {1}", [String(describing: (Format.count(model.selectedCount))), String(describing: (Format.bytes(model.selectedSize)))]))
                    .font(.numeric(11.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
    }

    private func groupCard(_ group: DuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    model.toggleExpanded(group)
                } label: {
                    Image(systemName: model.expanded.contains(group.id) ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textFaint)
                        .frame(width: 14)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(model.expanded.contains(group.id) ? L("收起重复组") : L("展开重复组")))

                Button {
                    model.toggleGroup(group)
                } label: {
                    Image(systemName: model.groupSelected(group) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundStyle(model.groupSelected(group) ? Theme.accent : Theme.textFaint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(model.groupSelected(group) ? L("取消选择这组重复文件") : L("选择这组重复文件")))

                AppIcon(url: group.files[0].url, size: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(group.files[0].name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(L("{0} 份相同文件 · 每份 {1}", [String(describing: (group.files.count)), String(describing: (Format.bytes(group.size)))]))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textFaint)
                }
                .contentShape(Rectangle())
                .onTapGesture { model.toggleExpanded(group) }

                Spacer()

                Tag(text: L("可回收 {0}", [String(describing: (Format.bytes(group.wasted)))]), color: Theme.accent)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)

            if model.expanded.contains(group.id) {
                Divider().overlay(Theme.stroke)
                VStack(spacing: 1) {
                    ForEach(Array(group.files.enumerated()), id: \.element.id) { index, file in
                        fileRow(file, isKeeper: index == 0)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
    }

    private func fileRow(_ file: DuplicateFile, isKeeper: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                model.toggle(file)
            } label: {
                Image(systemName: isKeeper
                      ? "lock.fill"
                      : (model.isSelected(file) ? "checkmark.circle.fill" : "circle"))
                    .font(.system(size: isKeeper ? 10 : 13))
                    .foregroundStyle(isKeeper ? Theme.textFaint : (model.isSelected(file) ? Theme.accent : Theme.textFaint))
                    .frame(width: 14)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(isKeeper ? L("保留此文件") : (model.isSelected(file) ? L("取消选择 {0}", [String(describing: (file.name))]) : L("选择 {0}", [String(describing: (file.name))]))))
            .disabled(isKeeper)

            Text(file.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
                .truncationMode(.middle)

            if isKeeper {
                Tag(text: L("保留"), color: Theme.secondary)
            }

            Spacer(minLength: 6)

            Text(Format.date(file.modified))
                .font(.system(size: 9.5))
                .foregroundStyle(Theme.textFaint)

            Text(Format.bytes(file.size))
                .font(.numeric(10.5))
                .foregroundStyle(Theme.textFaint)
                .frame(width: 70, alignment: .trailing)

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
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let report = model.report {
                Text(L("{0}，失败 {1} 项", [String(describing: (report.freedSummary)), String(describing: (report.failures.count))]))
                    .font(.system(size: 11))
                    .foregroundStyle(report.failures.isEmpty ? Theme.accent : Theme.warn)
            } else {
                Text(model.selected.isEmpty
                     ? L("默认已勾选副本，原始文件保持不动")
                     : L("已选 {0} 份 · {1}", [String(describing: (Format.count(model.selectedCount))), String(describing: (Format.bytes(model.selectedSize)))]))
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
                Label(cleaning ? L("正在移除…") : L("移除所选副本"), systemImage: "trash")
            }
            .buttonStyle(PrimaryButtonStyle(compact: true))
            .disabled(model.selected.isEmpty || cleaning)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }
}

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
    /// 用户选择忽略的重复组
    @Published var ignoredGroups: Set<String> = []
    @Published var scanning = false
    @Published var hasScanned = false
    @Published var stage = ""
    @Published var progress: Double = 0
    @Published var report: CleanReport?
    /// 扫描后被修改、本次跳过删除的文件数量
    @Published var changedCount = 0
    /// 分组 ID -> 用户指定的保留文件路径；未指定时使用第一份（最早修改）
    private var keepers: [String: String] = [:]

    var visibleGroups: [DuplicateGroup] {
        groups.filter { !ignoredGroups.contains($0.id) }
    }

    var totalWasted: Int64 {
        visibleGroups.reduce(0) { $0 + $1.wasted }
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
        ignoredGroups = []

        // 不默认勾选任何副本：由用户逐项确认后再删除，避免误删重复文件
        selected = []
        keepers = keepers.filter { key, _ in found.contains { $0.id == key } }
        expanded = Set(found.prefix(1).map { $0.id })
        scanning = false
        hasScanned = true
        stage = token.isCancelled ? L("已停止扫描，结果可能不完整") : L("扫描完成")
        progress = token.isCancelled ? progress : 1
    }

    /// 停止扫描，保留已经找到的分组
    func cancelScan() {
        scanToken?.cancel()
    }

    func isSelected(_ file: DuplicateFile) -> Bool {
        selected.contains(file.id)
    }

    /// 当前分组的保留文件：优先用户指定，否则为第一份（最早修改）
    func keeper(of group: DuplicateGroup) -> DuplicateFile {
        if let path = keepers[group.id], let match = group.files.first(where: { $0.url.path == path }) {
            return match
        }
        return group.files[0]
    }

    func isKeeper(_ file: DuplicateFile, in group: DuplicateGroup) -> Bool {
        keeper(of: group).id == file.id
    }

    /// 切换保留项：新保留文件自动取消勾选
    func setKeeper(_ file: DuplicateFile, in group: DuplicateGroup) {
        keepers[group.id] = file.url.path
        selected.remove(file.id)
    }

    func toggle(_ file: DuplicateFile, in group: DuplicateGroup) {
        // 保留文件不允许勾选删除
        guard !isKeeper(file, in: group) else { return }
        if selected.contains(file.id) {
            selected.remove(file.id)
        } else {
            selected.insert(file.id)
        }
    }

    func ignoreGroup(_ group: DuplicateGroup) {
        ignoredGroups.insert(group.id)
        selected.subtract(group.files.map(\.id))
    }

    private func selectableIDs(in group: DuplicateGroup) -> Set<String> {
        let keep = keeper(of: group).id
        return Set(group.files.filter { $0.id != keep }.map { $0.id })
    }

    func groupSelected(_ group: DuplicateGroup) -> Bool {
        let ids = selectableIDs(in: group)
        return !ids.isEmpty && ids.isSubset(of: selected)
    }

    func toggleGroup(_ group: DuplicateGroup) {
        let ids = selectableIDs(in: group)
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
        changedCount = 0
        let chosen = groups.flatMap { $0.files }.filter { selected.contains($0.id) }

        // 删除前复核 size + mtime：扫描后被编辑过的文件不再按重复副本删除
        var unchanged: [DuplicateFile] = []
        var changedIDs = Set<String>()
        for file in chosen {
            let values = try? file.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let currentSize = values?.fileSize.map { Int64($0) }
            let currentModified = values?.contentModificationDate
            let sameSize = currentSize == file.size
            let sameTime: Bool
            if let old = file.modified, let now = currentModified {
                sameTime = abs(old.timeIntervalSince(now)) < 1
            } else {
                sameTime = file.modified == nil && currentModified == nil
            }
            if sameSize && sameTime {
                unchanged.append(file)
            } else {
                changedIDs.insert(file.id)
            }
        }
        changedCount = changedIDs.count
        guard !unchanged.isEmpty else {
            self.report = nil
            selected.subtract(changedIDs)
            return
        }

        let entries = unchanged.map {
            ScanEntry(url: $0.url, size: $0.size, modified: $0.modified, isDirectory: false)
        }
        let report = await Cleaner.trash(entries)
        self.report = report
        // 试运行只列结果，不动列表、不写历史
        guard !report.preview else { return }

        let removed = Set(report.removed)
        var updated: [DuplicateGroup] = []
        for group in groups {
            let remain = group.files.filter {
                !removed.contains($0.url.path) && !changedIDs.contains($0.id)
            }
            if remain.count > 1 {
                updated.append(DuplicateGroup(hash: group.hash, size: group.size, files: remain))
            }
        }
        groups = updated
        selected = []
        keepers = keepers.filter { key, _ in updated.contains { $0.id == key } }
        ignoredGroups = ignoredGroups.filter { id in updated.contains { $0.id == id } }
        expanded = expanded.filter { id in groups.contains { $0.id == id } }

        HistoryStore.shared.append(ActivityRecord(
            kind: .duplicates,
            title: L("清理重复文件"),
            detail: L("移除 {0} 个副本，失败 {1} 项", [String(describing: (report.removedCount)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removedCount,
            restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
        ))
    }
}

struct DuplicatesView: View {
    @StateObject private var model = DuplicatesModel()
    @EnvironmentObject private var state: AppState
    @ObservedObject private var prefs = Preferences.shared
    @State private var cleaning = false
    @State private var pendingConfirm: CleanConfirmRequest?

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
        .cleanConfirm($pendingConfirm)
    }

    private func requestClean() {
        guard model.selectedCount > 0, !cleaning else { return }
        let execute = { runClean() }
        guard prefs.confirmBeforeClean else {
            execute()
            return
        }
        pendingConfirm = CleanConfirmRequest(
            title: L("确认移除选中的重复副本？"),
            message: L("将移除 {0} 份副本，约 {1}，每组原始文件会保留。", [String(describing: (model.selectedCount)), String(describing: (Format.bytes(model.selectedSize)))]),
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
                if model.changedCount > 0 {
                    state.showToast(L("{0}，{1} 个文件扫描后被修改已跳过", [
                        String(describing: (report.freedSummary)),
                        String(describing: (model.changedCount))
                    ]), offerEmptyTrash: report.trashedBytes > 0)
                } else {
                    state.showToast(report.freedSummary, offerEmptyTrash: report.trashedBytes > 0)
                }
            } else if model.changedCount > 0 {
                state.showToast(L("{0} 个文件在扫描后被修改，已跳过删除", [String(describing: (model.changedCount))]))
            }
            cleaning = false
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
                        ForEach(model.visibleGroups) { group in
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
                Text(L("{0} 组重复文件 · 可回收 {1}", [String(describing: (Format.count(model.visibleGroups.count))), String(describing: (Format.bytes(model.totalWasted)))]))
                    .font(.display(15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(L("每组保留一份原始文件（右键可更换保留项），只删除多出来的副本"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            if !model.ignoredGroups.isEmpty {
                Button(L("恢复已忽略的 {0} 组", [String(describing: (model.ignoredGroups.count))])) {
                    model.ignoredGroups = []
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }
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
                    ForEach(Array(group.files.enumerated()), id: \.element.id) { _, file in
                        fileRow(file, group: group)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
        .contextMenu {
            Button(L("忽略此组")) { model.ignoreGroup(group) }
        }
    }

    private func fileRow(_ file: DuplicateFile, group: DuplicateGroup) -> some View {
        let isKeeper = model.isKeeper(file, in: group)
        return HStack(spacing: 10) {
            Button {
                model.toggle(file, in: group)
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
        .contextMenu {
            Button(L("快速查看")) { QuickLookCoordinator.shared.show(file.url) }
            Button(L("在访达中显示")) { state.reveal(file.url) }
            if !isKeeper {
                Button(L("设为保留")) { model.setKeeper(file, in: group) }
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
                Text(model.selected.isEmpty
                     ? L("勾选不再需要的副本，每组原始文件保持不动")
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
                requestClean()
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

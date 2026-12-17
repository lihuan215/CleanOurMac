import SwiftUI

@MainActor
final class MailAttachmentsModel: ObservableObject {
    private var scanToken: ScanToken?

    deinit {
        // 视图被淘汰时取消仍在跑的后台扫描
        scanToken?.cancel()
    }

    @Published var files: [MailAttachment] = []
    @Published var selected: Set<String> = []
    @Published var scanning = false
    @Published var hasScanned = false
    @Published var progress: Double = 0
    @Published var filter: MailAttachment.Category?
    @Published var report: CleanReport?

    var visibleFiles: [MailAttachment] {
        guard let filter else { return files }
        return files.filter { $0.category == filter }
    }

    var selectedFiles: [MailAttachment] {
        files.filter { selected.contains($0.id) }
    }

    /// 按修改年份分组（从新到旧），便于按时间批量审阅附件
    var yearSections: [(year: Int, files: [MailAttachment])] {
        let calendar = Calendar.current
        var grouped: [Int: [MailAttachment]] = [:]
        for file in visibleFiles {
            let year = file.modified.map { calendar.component(.year, from: $0) } ?? 0
            grouped[year, default: []].append(file)
        }
        return grouped.keys.sorted(by: >).map { key in
            (key, (grouped[key] ?? []).sorted { $0.size > $1.size })
        }
    }

    var selectedSize: Int64 {
        selectedFiles.reduce(0) { $0 + $1.size }
    }

    var totalSize: Int64 {
        files.reduce(0) { $0 + $1.size }
    }

    func size(of category: MailAttachment.Category) -> Int64 {
        files.filter { $0.category == category }.reduce(0) { $0 + $1.size }
    }

    func count(of category: MailAttachment.Category) -> Int {
        files.filter { $0.category == category }.count
    }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        hasScanned = false
        report = nil
        selected = []
        filter = nil
        progress = 0
        let token = ScanToken()
        scanToken = token

        let found = await MailScanner.scan(token: token) { [weak self] ratio in
            self?.progress = ratio
        }
        files = found
        scanning = false
        hasScanned = true
        progress = 1
    }

    /// 停止扫描，保留已经找到的附件
    func cancelScan() {
        scanToken?.cancel()
    }

    func toggle(_ file: MailAttachment) {
        if selected.contains(file.id) {
            selected.remove(file.id)
        } else {
            selected.insert(file.id)
        }
    }

    func isSelected(_ file: MailAttachment) -> Bool {
        selected.contains(file.id)
    }

    func selectAllVisible() {
        selected = Set(visibleFiles.map { $0.id })
    }

    func clearSelection() {
        selected = []
    }

    func clean() async {
        guard !selectedFiles.isEmpty else { return }
        let entries = selectedFiles.map {
            ScanEntry(url: $0.url, size: $0.size, modified: $0.modified, isDirectory: false)
        }
        let report = await Cleaner.trash(entries)
        self.report = report
        // 试运行只列结果，不动列表、不写历史
        guard !report.preview else { return }

        let removed = Set(report.removed)
        files.removeAll { removed.contains($0.url.path) }
        selected = []

        HistoryStore.shared.append(ActivityRecord(
            kind: .mail,
            title: L("清理邮件附件"),
            detail: L("移除 {0} 个附件，失败 {1} 项", [String(describing: (report.removedCount)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removedCount,
            restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
        ))
    }
}

struct MailAttachmentsView: View {
    @StateObject private var model = MailAttachmentsModel()
    @EnvironmentObject private var state: AppState
    @ObservedObject private var prefs = Preferences.shared
    @State private var cleaning = false
    @State private var pendingConfirm: CleanConfirmRequest?
    @State private var fdaDenied = FullDiskAccess.probe() == .denied

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            content
            footer
        }
        .task {
            fdaDenied = FullDiskAccess.probe() == .denied
            if !model.hasScanned { await model.scan() }
        }
        .cleanConfirm($pendingConfirm)
    }

    private func requestClean() {
        guard !model.selectedFiles.isEmpty, !cleaning else { return }
        let execute = { runClean() }
        guard prefs.confirmBeforeClean else {
            execute()
            return
        }
        pendingConfirm = CleanConfirmRequest(
            title: L("确认清理选中的邮件附件？"),
            message: L("将清理 {0} 个附件，约 {1}。", [String(describing: (model.selectedFiles.count)), String(describing: (Format.bytes(model.selectedSize)))])
                + (MailScanner.isMailRunning ? " " + L("「邮件」正在运行，清理后已打开的附件可能需要重新下载。") : ""),
            confirmTitle: L("清理"),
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

    private var mailRunningBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "envelope.badge")
                .font(.system(size: 12))
                .foregroundStyle(Theme.warn)
            Text(L("「邮件」正在运行，附件可能仍在使用；建议退出邮件后再清理。"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textDim)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.warn.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.warn.opacity(0.25), lineWidth: 1))
        .padding(.horizontal, 22)
        .padding(.bottom, 8)
    }

    private var fdaBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.warn)
            Text(L("未获得完全磁盘访问权限，邮件附件可能无法被完整扫描"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textDim)
            Spacer()
            Button(L("去授权")) { FullDiskAccess.openSettings() }
                .buttonStyle(GhostButtonStyle(compact: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.warn.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.warn.opacity(0.25), lineWidth: 1))
        .padding(.horizontal, 22)
        .padding(.bottom, 8)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("邮件附件"))
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("清理「邮件」下载过的附件缓存，不会影响邮件正文"))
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
        if model.scanning && model.files.isEmpty {
            VStack(spacing: 14) {
                ProgressView().controlSize(.small)
                Text(L("正在扫描邮件附件…"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
                MeterBar(value: model.progress, height: 5)
                    .frame(width: 240)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.hasScanned && model.files.isEmpty {
            if fdaDenied {
                EmptyHint(symbol: "lock.shield",
                          title: L("无法读取邮件附件"),
                          detail: L("请在系统设置中为 CleanOurMac 开启完全磁盘访问权限后重新扫描"))
            } else {
                EmptyHint(symbol: "envelope.open",
                          title: L("没有邮件附件缓存"),
                          detail: L("可能还没有下载过附件，或者系统开启了邮件优化存储"))
            }
        } else {
            VStack(spacing: 0) {
                if fdaDenied {
                    fdaBanner
                        .padding(.top, 8)
                }
                if MailScanner.isMailRunning {
                    mailRunningBanner
                        .padding(.top, 8)
                }
                summary
                ScrollView {
                    LazyVStack(spacing: 4) {
                        if model.filter == nil {
                            ForEach(model.yearSections, id: \.year) { section in
                                HStack(spacing: 6) {
                                    Text(section.year == 0
                                         ? L("未知日期")
                                         : L("{0} 年", [String(describing: (section.year))]))
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(Theme.textDim)
                                    Text(L("{0} 项 · {1}", [
                                        String(describing: (section.files.count)),
                                        String(describing: (Format.bytes(section.files.reduce(0) { $0 + $1.size })))
                                    ]))
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(Theme.textFaint)
                                    Spacer()
                                }
                                .padding(.horizontal, 4)
                                .padding(.top, 6)
                                ForEach(section.files) { file in
                                    row(file)
                                }
                            }
                        } else {
                            ForEach(model.visibleFiles) { file in
                                row(file)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
            }
        }
    }

    private var summary: some View {
        HStack(spacing: 10) {
            filterChip(nil, title: L("全部"), count: model.files.count, size: model.totalSize)
            ForEach(MailAttachment.Category.allCases) { category in
                filterChip(category,
                           title: category.title,
                           count: model.count(of: category),
                           size: model.size(of: category))
            }
            Spacer()
            Button(L("全选当前列表")) { model.selectAllVisible() }
                .buttonStyle(GhostButtonStyle(compact: true))
                .disabled(model.visibleFiles.isEmpty)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 8)
    }

    private func filterChip(_ category: MailAttachment.Category?, title: String, count: Int, size: Int64) -> some View {
        let active = model.filter == category
        return Button {
            model.filter = category
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(title) · \(Format.count(count))")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(active ? .white : Theme.textDim)
                Text(Format.bytes(size))
                    .font(.numeric(11.5, weight: .semibold))
                    .foregroundStyle(active ? .white : Theme.text)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(active ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.card))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(active ? Color.clear : Theme.stroke, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func row(_ file: MailAttachment) -> some View {
        HStack(spacing: 10) {
            Button {
                model.toggle(file)
            } label: {
                Image(systemName: model.isSelected(file) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(model.isSelected(file) ? Theme.accent : Theme.textFaint)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(model.isSelected(file) ? L("取消选择 {0}", [String(describing: (file.name))]) : L("选择 {0}", [String(describing: (file.name))])))

            Image(systemName: file.category.icon)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textDim)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(file.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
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
                .font(.numeric(10.5, weight: .semibold))
                .foregroundStyle(Theme.textDim)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(model.isSelected(file) ? Theme.surface(0.045) : .clear)
        )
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
                Text(L("已选 {0} 项 · {1}", [String(describing: (Format.count(model.selected.count))), String(describing: (Format.bytes(model.selectedSize)))]))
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
                Label(cleaning ? L("正在移除…") : L("移除所选附件"), systemImage: "trash")
            }
            .buttonStyle(PrimaryButtonStyle(compact: true))
            .disabled(model.selected.isEmpty || cleaning)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }
}

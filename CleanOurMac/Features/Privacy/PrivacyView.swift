import SwiftUI

@MainActor
final class PrivacyModel: ObservableObject {
    private var scanToken: ScanToken?

    deinit {
        // 视图被淘汰时取消仍在跑的后台扫描
        scanToken?.cancel()
    }

    @Published var result = PrivacyScanResult()
    @Published var selected: Set<String> = []
    @Published var scanning = false
    @Published var hasScanned = false
    @Published var report: CleanReport?
    @Published var clipboardSummary = PrivacyScanner.clipboardSummary()

    var sections: [(category: PrivacyItem.Category, items: [PrivacyItem])] {
        PrivacyItem.Category.allCases.compactMap { category in
            let items = result.items.filter { $0.category == category }
            return items.isEmpty ? nil : (category, items)
        }
    }

    var selectedItems: [PrivacyItem] {
        result.items.filter { selected.contains($0.id) }
    }

    var selectedSize: Int64 {
        selectedItems.reduce(0) { $0 + $1.size }
    }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        hasScanned = false
        report = nil
        selected = []
        clipboardSummary = PrivacyScanner.clipboardSummary()
        let token = ScanToken()
        scanToken = token

        let found = await PrivacyScanner.scan(token: token)
        result = found
        // 运行中的浏览器默认不勾选：删除打开中的历史/缓存会被立刻写回，也容易损坏数据库
        let running = found.runningBrowsers
        selected = Set(found.items.filter { item in
            !running.contains { item.label.hasPrefix($0) }
        }.map { $0.id })
        scanning = false
        hasScanned = true
    }

    /// 停止扫描，保留已经扫到的痕迹
    func cancelScan() {
        scanToken?.cancel()
    }

    func toggle(_ item: PrivacyItem) {
        if selected.contains(item.id) {
            selected.remove(item.id)
        } else {
            selected.insert(item.id)
        }
    }

    func isSelected(_ item: PrivacyItem) -> Bool {
        selected.contains(item.id)
    }

    func toggleSection(_ section: (category: PrivacyItem.Category, items: [PrivacyItem])) {
        let ids = Set(section.items.map { $0.id })
        if ids.isSubset(of: selected) {
            selected.subtract(ids)
        } else {
            selected.formUnion(ids)
        }
    }

    func sectionSelected(_ section: (category: PrivacyItem.Category, items: [PrivacyItem])) -> Bool {
        !section.items.isEmpty && section.items.allSatisfy { selected.contains($0.id) }
    }

    func clean() async {
        guard !selectedItems.isEmpty else { return }
        let entries = selectedItems.map { $0.entry }
        let report = await Cleaner.trash(entries)
        self.report = report
        // 试运行只列结果，不动列表、不写历史
        guard !report.preview else { return }

        let removed = Set(report.removed)
        result.items.removeAll { removed.contains($0.url.path) }
        selected = []

        HistoryStore.shared.append(ActivityRecord(
            kind: .privacy,
            title: L("清理隐私痕迹"),
            detail: L("移除 {0} 项，失败 {1} 项", [String(describing: (report.removedCount)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removedCount
        ))
    }

    func clearClipboard() {
        PrivacyScanner.clearClipboard()
        clipboardSummary = PrivacyScanner.clipboardSummary()
    }
}

struct PrivacyView: View {
    @StateObject private var model = PrivacyModel()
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
                Text(L("隐私清理"))
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("清除浏览历史、网页缓存、最近使用记录与剪贴板内容"))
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
        if model.scanning && model.result.items.isEmpty {
            VStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(L("正在检查隐私痕迹…"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(spacing: 14) {
                    if !model.result.runningBrowsers.isEmpty {
                        runningBanner
                    }
                    clipboardCard

                    ForEach(model.sections, id: \.category.id) { section in
                        sectionCard(section)
                    }

                    if model.hasScanned && model.result.items.isEmpty {
                        EmptyHint(symbol: "hand.raised.slash",
                                  title: L("没有发现隐私痕迹"),
                                  detail: L("浏览记录与最近项目都是空的"))
                            .frame(height: 200)
                    }
                }
                .padding(22)
            }
        }
    }

    private var runningBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.warn)
            Text(L("{0} 正在运行，已默认取消勾选它的记录；退出浏览器后再清理，避免记录被重新写回", [String(describing: (model.result.runningBrowsers.joined(separator: L("、"))))]))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textDim)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.warn.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.warn.opacity(0.25), lineWidth: 1))
    }

    private var clipboardCard: some View {
        HStack(spacing: 13) {
            IconBadge(symbol: "doc.on.clipboard", gradient: Theme.warmGradient, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("剪贴板"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text(model.clipboardSummary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            Button(L("清空剪贴板")) {
                model.clearClipboard()
                state.showToast(L("剪贴板已清空"))
            }
            .buttonStyle(GhostButtonStyle(compact: true))
            .disabled(model.clipboardSummary == L("剪贴板为空"))
        }
        .card(padding: 14, radius: 14)
    }

    private func sectionCard(_ section: (category: PrivacyItem.Category, items: [PrivacyItem])) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    model.toggleSection(section)
                } label: {
                    Image(systemName: model.sectionSelected(section) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 12.5))
                        .foregroundStyle(model.sectionSelected(section) ? Theme.accent : Theme.textFaint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("\(model.sectionSelected(section) ? L("取消选择") : L("选择")) \(section.category.title)"))

                Image(systemName: section.category.icon)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textDim)
                Text(section.category.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(section.category.detail)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
                Spacer()
                Text(Format.bytes(section.items.reduce(0) { $0 + $1.size }))
                    .font(.numeric(10.5, weight: .semibold))
                    .foregroundStyle(Theme.textDim)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 1) {
                ForEach(section.items) { item in
                    itemRow(item)
                }
            }
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
        }
    }

    private func itemRow(_ item: PrivacyItem) -> some View {
        HStack(spacing: 10) {
            Button {
                model.toggle(item)
            } label: {
                Image(systemName: model.isSelected(item) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(model.isSelected(item) ? Theme.accent : Theme.textFaint)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(model.isSelected(item) ? L("取消选择 {0}", [String(describing: (item.name))]) : L("选择 {0}", [String(describing: (item.name))])))

            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text(item.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .contentShape(Rectangle())
            .onTapGesture { model.toggle(item) }

            Spacer(minLength: 8)

            Text(Format.bytes(item.size))
                .font(.numeric(10.5))
                .foregroundStyle(Theme.textDim)

            Button {
                state.reveal(item.url)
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
                Text(L("已选 {0} 项 · {1}", [String(describing: (Format.count(model.selected.count))), String(describing: (Format.bytes(model.selectedSize)))]))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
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
                Label(cleaning ? L("正在清理…") : L("清理所选痕迹"), systemImage: "trash")
            }
            .buttonStyle(PrimaryButtonStyle(compact: true))
            .disabled(model.selected.isEmpty || cleaning)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }
}

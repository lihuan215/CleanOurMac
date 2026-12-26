import SwiftUI

@MainActor
final class CleanupModel: ObservableObject {
    private var scanToken: ScanToken?

    deinit {
        // 视图被淘汰时取消仍在跑的后台扫描
        scanToken?.cancel()
    }

    @Published var results: [RuleResult] = []
    @Published var selected: Set<String> = []
    @Published var expanded: Set<String> = []
    @Published var scanning = false
    @Published var hasScanned = false
    @Published var progress: ScanEngine.Progress?
    @Published var report: CleanReport?

    var groupedResults: [(group: String, rules: [RuleResult])] {
        var order: [String] = []
        var map: [String: [RuleResult]] = [:]
        for result in results where !result.entries.isEmpty {
            if map[result.rule.group] == nil {
                order.append(result.rule.group)
                map[result.rule.group] = []
            }
            map[result.rule.group]?.append(result)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var allEntries: [ScanEntry] {
        results.flatMap { $0.entries }
    }

    var totalJunk: Int64 {
        results.reduce(0) { $0 + $1.totalSize }
    }

    var selectedEntries: [ScanEntry] {
        allEntries.filter { selected.contains($0.id) }
    }

    var selectedSize: Int64 {
        selectedEntries.reduce(0) { $0 + $1.size }
    }

    // MARK: - 扫描

    func scan() async {
        guard !scanning else { return }
        scanning = true
        hasScanned = false
        report = nil
        progress = nil
        let token = ScanToken()
        scanToken = token
        let rules = ScanRule.catalog()
        let found = await ScanEngine.scan(rules: rules, token: token) { [weak self] progress in
            self?.progress = progress
        }
        results = found
        // 默认勾选“安全且默认选中”的条目
        var defaults: Set<String> = []
        for result in found where result.selectedByDefault {
            result.entries.forEach { defaults.insert($0.id) }
        }
        selected = defaults
        expanded = []
        scanning = false
        hasScanned = true
        progress = nil
    }

    /// 用户点“停止”：保留已经扫到的结果
    func cancelScan() {
        scanToken?.cancel()
    }

    // MARK: - 选择

    func isRuleSelected(_ result: RuleResult) -> Bool {
        !result.entries.isEmpty && result.entries.allSatisfy { selected.contains($0.id) }
    }

    func toggleRule(_ result: RuleResult) {
        let ids = Set(result.entries.map { $0.id })
        if isRuleSelected(result) {
            selected.subtract(ids)
        } else {
            selected.formUnion(ids)
        }
    }

    func toggleEntry(_ entry: ScanEntry) {
        if selected.contains(entry.id) {
            selected.remove(entry.id)
        } else {
            selected.insert(entry.id)
        }
    }

    func selectAllSafe() {
        var ids: Set<String> = []
        for result in results where result.rule.risk == .safe {
            result.entries.forEach { ids.insert($0.id) }
        }
        selected = ids
    }

    func clearSelection() {
        selected = []
    }

    // MARK: - 清理

    func clean() async {
        let entries = selectedEntries
        guard !entries.isEmpty else { return }
        let report = await Cleaner.trash(entries)
        self.report = report

        let removedSet = Set(report.removed)
        selected.subtract(removedSet)
        for index in results.indices {
            let removedSize = results[index].entries
                .filter { removedSet.contains($0.path) }
                .reduce(0) { $0 + $1.size }
            results[index].entries.removeAll { removedSet.contains($0.path) }
            results[index].totalSize = max(0, results[index].totalSize - removedSize)
        }

        HistoryStore.shared.append(ActivityRecord(
            kind: .cleanup,
            title: L("清理系统垃圾"),
            detail: L("移除 {0} 项，失败 {1} 项", [String(describing: (report.removedCount)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removedCount,
            restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
        ))
    }
}

// MARK: - 视图

struct CleanupView: View {
    @StateObject private var model = CleanupModel()
    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject private var display = DisplayOptions.shared
    @State private var cleaning = false
    @State private var pendingConfirm: CleanConfirmRequest?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke.opacity(0.7))
            content
            footer
        }
        .task {
            if !model.hasScanned { await model.scan() }
        }
        .cleanConfirm($pendingConfirm)
    }

    private func requestClean() {
        guard !model.selectedEntries.isEmpty, !cleaning else { return }
        let execute = { runClean() }
        guard prefs.confirmBeforeClean else {
            execute()
            return
        }
        let trashPrefix = NSHomeDirectory() + "/.Trash/"
        let hasTrash = model.selectedEntries.contains { $0.path.hasPrefix(trashPrefix) }
        var message = L("将清理 {0} 项，约 {1}。", [String(describing: (model.selectedEntries.count)), String(describing: (Format.bytes(model.selectedSize)))])
        if hasTrash {
            message += " " + L("其中的废纸篓内容会被永久删除，无法恢复。")
        }
        pendingConfirm = CleanConfirmRequest(
            title: L("确认清理选中的项目？"),
            message: message,
            confirmTitle: L("清理"),
            action: execute
        )
    }

    private func runClean() {
        guard !cleaning else { return }
        Task {
            cleaning = true
            await model.clean()
            state.refreshDisk()
            state.refreshTrash()
            cleaning = false
            if let report = model.report {
                state.showToast(
                    L("清理完成，释放 {0}", [String(describing: (Format.bytes(report.freed)))]),
                    offerEmptyTrash: report.trashedBytes > 0
                )
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(L("系统垃圾"))
                    .font(.display(28, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("扫描缓存、日志、废纸篓与开发残留，默认只勾选安全项"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textDim)
            }
            Spacer()
            if model.hasScanned {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(Format.bytes(model.totalJunk))
                        .font(.display(22, weight: .bold))
                        .foregroundStyle(
                            LinearGradient(colors: [Theme.accent, Color(hex: 0x4FB4FF)],
                                           startPoint: .leading, endPoint: .trailing)
                        )
                        .contentTransition(.numericText())
                        .animation(Motion.easeOut(0.4, reduceMotion: reduceMotion), value: model.totalJunk)
                    Text(L("可清理"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            ScanButton(
                scanning: model.scanning,
                start: { Task { await model.scan() } },
                stop: { model.cancelScan() }
            )
            // 与底部栏等价的清理入口：窗口底边被移出屏幕时仍可从头部触发
            if model.hasScanned && !model.scanning {
                Button {
                    requestClean()
                } label: {
                    Label(cleaning ? L("清理中…") : L("开始清理"), systemImage: "sparkles")
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))
                .disabled(model.selectedEntries.isEmpty || cleaning)
                .opacity(model.selectedEntries.isEmpty ? 0.45 : 1)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 18)
    }

    @ViewBuilder
    private var content: some View {
        if model.scanning {
            ScanOrb(
                progress: scanProgress,
                phase: model.progress?.currentRule ?? L("正在准备…"),
                detail: L("正在分析缓存、日志与开发残留")
            )
        } else if !model.hasScanned {
            EmptyHint(symbol: "magnifyingglass", title: L("尚未扫描"), detail: L("点击“重新扫描”开始分析磁盘"))
        } else if model.groupedResults.isEmpty {
            EmptyHint(symbol: "checkmark.seal", title: L("没有发现可清理的内容"), detail: L("系统目前很干净"))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    summaryCard

                    ForEach(model.groupedResults, id: \.group) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Text(L(group.group).uppercased())
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .tracking(1.0)
                                    .foregroundStyle(Theme.textDim)
                                LinearGradient(colors: [Theme.stroke, Theme.stroke.opacity(0.1)],
                                               startPoint: .leading, endPoint: .trailing)
                                    .frame(height: 1)
                                Text(L("{0} 类", [String(describing: (group.rules.count))]))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Theme.textFaint)
                            }
                            .padding(.top, 6)
                            .padding(.horizontal, 2)

                            ForEach(group.rules) { result in
                                RuleRow(
                                    result: result,
                                    isExpanded: model.expanded.contains(result.id),
                                    isSelected: model.isRuleSelected(result),
                                    isPartiallySelected: result.entries.contains { model.selected.contains($0.id) } && !model.isRuleSelected(result),
                                    selectedIDs: model.selected,
                                    onToggleRule: { model.toggleRule(result) },
                                    onTrack: {
                                        if model.expanded.contains(result.id) {
                                            model.expanded.remove(result.id)
                                        } else {
                                            model.expanded.insert(result.id)
                                        }
                                    },
                                    onToggleEntry: { model.toggleEntry($0) },
                                    onReveal: { state.reveal($0) }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
            }
        }
    }

    private var scanProgress: Double {
        model.progress.map { Double($0.completed) / Double(max(1, $0.total)) } ?? 0.02
    }

    private var hitRuleCount: Int {
        model.results.filter { !$0.entries.isEmpty }.count
    }

    private var summaryCard: some View {
        HStack(spacing: 20) {
            stat(value: Format.bytes(model.totalJunk), label: L("扫描发现"), tint: Theme.accent)
            statDivider
            stat(value: Format.bytes(model.selectedSize), label: L("已选择"), tint: Theme.text)
            statDivider
            stat(value: "\(hitRuleCount)", label: L("命中规则"), tint: Theme.text)
            Spacer(minLength: 12)
            Text(L("只删除勾选内容，个人文件先进废纸篓"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textFaint)
        }
        .card(padding: 16, radius: 16)
    }

    private func stat(value: String, label: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.numeric(16, weight: .bold))
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textFaint)
        }
    }

    private var statDivider: some View {
        Rectangle()
            .fill(Theme.stroke)
            .frame(width: 1, height: 30)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button(L("全选安全项")) { model.selectAllSafe() }
                .buttonStyle(GhostButtonStyle(compact: true))
            Button(L("取消全选")) { model.clearSelection() }
                .buttonStyle(GhostButtonStyle(compact: true))

            if let report = model.report {
                Text(report.failures.isEmpty
                     ? report.freedSummary
                     : L("{0}，{1} 项失败", [String(describing: (report.freedSummary)), String(describing: (report.failures.count))]))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(report.failures.isEmpty ? Theme.accent : Theme.warn)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 1) {
                Text(L("已选 {0} 项", [String(describing: (model.selectedEntries.count))]))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
                Text(Format.bytes(model.selectedSize))
                    .font(.numeric(15, weight: .bold))
                    .foregroundStyle(model.selectedSize > 0 ? Theme.accent : Theme.textFaint)
                    .contentTransition(.numericText())
                    .animation(Motion.easeOut(0.3, reduceMotion: reduceMotion), value: model.selectedSize)
            }

            Button {
                requestClean()
            } label: {
                Label(cleaning ? L("清理中…") : L("开始清理"), systemImage: "sparkles")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(model.selectedEntries.isEmpty || cleaning)
            .opacity(model.selectedEntries.isEmpty ? 0.45 : 1)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background {
            // 减弱透明度时去掉磨砂，只留实色底
            if !display.reduceTransparency {
                Rectangle().fill(.ultraThinMaterial)
            }
        }
        .background(Theme.backgroundLift.opacity(display.reduceTransparency ? 0.9 : 0.35))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(LinearGradient(colors: [Theme.stroke.opacity(0.25), Theme.stroke],
                                     startPoint: .top, endPoint: .bottom))
                .frame(height: 1)
        }
    }
}

// MARK: - 单条规则行

private struct RuleRow: View {
    let result: RuleResult
    let isExpanded: Bool
    let isSelected: Bool
    let isPartiallySelected: Bool
    let selectedIDs: Set<String>
    let onToggleRule: () -> Void
    let onTrack: () -> Void
    let onToggleEntry: (ScanEntry) -> Void
    let onReveal: (URL) -> Void

    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Button(action: onToggleRule) {
                    Image(systemName: isSelected ? "checkmark.circle.fill"
                          : (isPartiallySelected ? "circle.lefthalf.filled" : "circle"))
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(isSelected || isPartiallySelected ? Theme.accent : Theme.textDim)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(isSelected
                                         ? L("取消选择 {0}", [L(result.rule.name)])
                                         : L("选择 {0}", [L(result.rule.name)])))

                IconBadge(symbol: result.rule.icon,
                          gradient: result.rule.risk == .caution
                              ? Theme.warmGradient
                              : Theme.groupGradient(result.rule.group),
                          size: 36)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(L(result.rule.name))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        if result.rule.risk == .caution {
                            Tag(text: L("注意"), color: Theme.warn)
                        }
                        if result.rule.requiresAdmin {
                            Tag(text: L("需授权"), color: Theme.secondary)
                        }
                    }
                    Text(L(result.rule.subtitle))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)

                    if result.skipped > 0 {
                        Text(result.truncated
                             ? L("跳过 {0} 项无响应，其余条目未计入", [String(describing: (result.skipped))])
                             : L("跳过 {0} 项无响应或无权限", [String(describing: (result.skipped))]))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.warn.opacity(0.92))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text(Format.bytes(result.totalSize))
                    .font(.numeric(13.5, weight: .semibold))
                    .foregroundStyle(isSelected ? Theme.text : Theme.textDim)

                Button(action: onTrack) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.textDim)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Theme.surface(hovering ? 0.12 : 0.06)))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(isExpanded ? L("收起条目") : L("展开条目")))
                .opacity(result.entries.isEmpty ? 0.25 : 1)
                .disabled(result.entries.isEmpty)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .contentShape(Rectangle())

            if isExpanded {
                VStack(spacing: 0) {
                    Divider()
                        .overlay(Theme.stroke.opacity(0.5))
                        .padding(.horizontal, 15)
                        .padding(.bottom, 4)

                    ForEach(result.entries) { entry in
                        HStack(spacing: 10) {
                            Button {
                                onToggleEntry(entry)
                            } label: {
                                Image(systemName: selectedIDs.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(selectedIDs.contains(entry.id) ? Theme.accent : Theme.textFaint)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(selectedIDs.contains(entry.id) ? L("取消选择 {0}", [String(describing: (entry.name))]) : L("选择 {0}", [String(describing: (entry.name))])))

                            Text(entry.name)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textDim)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer()

                            Text(Format.date(entry.modified))
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textFaint)

                            Text(Format.bytes(entry.size))
                                .font(.numeric(11))
                                .foregroundStyle(Theme.textDim)
                                .frame(width: 64, alignment: .trailing)

                            Button {
                                onReveal(entry.url)
                            } label: {
                                Image(systemName: "arrow.up.forward.square")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textFaint)
                                    .frame(width: 22, height: 22)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L("在访达中显示"))
                        }
                        .padding(.horizontal, 15)
                        .padding(.leading, 20)
                        .padding(.vertical, 6)
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.glassFill(strength: hovering || isSelected ? 1.5 : 1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isSelected || isPartiallySelected
                        ? LinearGradient(colors: [Theme.accent.opacity(0.60), Theme.accent.opacity(0.18)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)
                        : Theme.glassBorder(),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(hovering ? 0.28 : 0.16), radius: hovering ? 16 : 10, y: hovering ? 8 : 4)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.16), value: hovering)
    }
}

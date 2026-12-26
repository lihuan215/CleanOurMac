import SwiftUI

@MainActor
final class DashboardModel: ObservableObject {
    @Published var scanning = false
    @Published var junk: Int64 = 0
    @Published var cleaned = false
    @Published var progress: ScanEngine.Progress?
    private var scanToken: ScanToken?

    deinit {
        scanToken?.cancel()
    }

    /// 只扫描“安全 + 默认勾选”的规则，作为体检结果
    func quickScan() async {
        guard !scanning else { return }
        scanning = true
        cleaned = false
        if let cached = SafeScanCache.shared.cached() {
            junk = cached.reduce(0) { $0 + $1.totalSize }
            scanning = false
            progress = nil
            return
        }
        let token = ScanToken()
        scanToken = token
        let rules = ScanRule.catalog().filter { $0.risk == .safe && $0.defaultSelected }
        let results = await ScanEngine.scan(rules: rules, token: token) { [weak self] progress in
            self?.progress = progress
        }
        if !token.isCancelled { SafeScanCache.shared.store(results) }
        junk = results.reduce(0) { $0 + $1.totalSize }
        scanning = false
        progress = nil
        scanToken = nil
    }

    /// 停止体检：保留已经扫到的部分结果，不写入缓存
    func cancelScan() {
        scanToken?.cancel()
        progress = nil
    }
}

struct DashboardView: View {
    @StateObject private var model = DashboardModel()
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var history: HistoryStore
    @AppStorage("lastKnownUpdateCount") private var knownUpdates = 0

    private let spacing: CGFloat = 14

    var body: some View {
        ScrollView {
            // 间距收紧到 14：默认窗口下两排磁贴完整露出，「最近活动」露头提示可滚动
            VStack(alignment: .leading, spacing: 14) {
                header
                healthSummary
                trashSummary
                bento
                recentActivity
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 28)
        }
        .task {
            state.refreshDisk()
            state.refreshTrash()
            if model.junk == 0 && !model.scanning { await model.quickScan() }
        }
    }

    // MARK: - 健康摘要

    private var healthSummary: some View {
        let ratio = state.disk.usedRatio
        let junk = model.junk
        let title: String
        let detail: String
        let symbol: String
        let gradient: LinearGradient
        if model.scanning {
            title = L("正在扫描…")
            if let progress = model.progress {
                detail = L("正在扫描 {0}（{1}/{2}）", [
                    L(progress.currentRule),
                    String(describing: (progress.completed)),
                    String(describing: (progress.total))
                ])
            } else {
                detail = L("正在扫描安全规则，稍后给出健康建议")
            }
            symbol = "stethoscope"
            gradient = Theme.accentGradient
        } else if ratio > 0.85 {
            title = L("磁盘空间紧张")
            detail = L("已用 {0}%，建议清理大文件与系统垃圾", [String(describing: (Int(ratio * 100)))])
            symbol = "exclamationmark.triangle.fill"
            gradient = Theme.warmGradient
        } else if junk > 0 {
            title = L("发现可清理的垃圾")
            detail = L("约 {0} 可安全清理，可前往系统垃圾或智能扫描处理", [String(describing: (Format.bytes(junk)))])
            symbol = "sparkles"
            gradient = Theme.accentGradient
        } else if knownUpdates > 0 {
            title = L("发现 {0} 个应用可更新", [String(describing: (knownUpdates))])
            detail = L("可前往「应用更新」查看新版本与更新说明")
            symbol = "arrow.down.circle.fill"
            gradient = Theme.accentGradient
        } else {
            title = L("Mac 状态良好")
            detail = L("磁盘空间充足，暂未发现安全垃圾")
            symbol = "checkmark.seal.fill"
            gradient = Theme.accentGradient
        }
        return HStack(spacing: 12) {
            IconBadge(symbol: symbol, gradient: gradient, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            if junk > 0 && !model.scanning {
                Button(L("前往清理")) { state.module = .cleanup }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(L("磁盘已用 {0}%", [String(describing: (Int(ratio * 100)))]))
                    .font(.numeric(11, weight: .semibold))
                    .foregroundStyle(ratio > 0.85 ? Theme.warn : Theme.accent)
                Text(L("可清理 {0}", [String(describing: (Format.bytes(junk)))]))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            }
        }
        .card(padding: 10, radius: 14)
    }

    // MARK: - 废纸篓

    /// 废纸篓非空时提示并可直接清空：移到废纸篓的项目清空后才真正释放空间
    @ViewBuilder
    private var trashSummary: some View {
        if !state.trash.isEmpty || !state.trash.accessible {
            HStack(spacing: 12) {
                IconBadge(symbol: "trash.fill", gradient: Theme.warmGradient, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    if state.trash.accessible {
                        Text(L("废纸篓中有 {0} 项", [String(describing: (state.trash.count))]))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Text(L("约 {0}，清空后才会真正释放磁盘空间", [String(describing: (Format.bytes(state.trash.size)))]))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textFaint)
                    } else {
                        Text(L("废纸篓"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Text(L("需要完全磁盘访问权限才能查看和清空废纸篓"))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
                Spacer(minLength: 8)
                if state.trash.accessible {
                    Button(L("在访达中显示")) {
                        state.reveal(TrashService.trashURL)
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                    Button(L("清空废纸篓")) {
                        state.requestEmptyTrash()
                    }
                    .buttonStyle(DangerButtonStyle(compact: true))
                } else {
                    Button(L("去授权")) {
                        FullDiskAccess.openSettings()
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                }
            }
            .card(padding: 10, radius: 14)
        }
    }

    // MARK: - 顶部问候

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(greeting)
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("磁盘已用 {0}，剩余 {1}", [String(describing: (Format.bytes(state.disk.used))), String(describing: (Format.bytes(state.disk.free)))]))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
            }
            Spacer()
            ScanButton(
                scanning: model.scanning,
                title: L("重新扫描"),
                start: { Task { await model.quickScan() } },
                stop: { model.cancelScan() }
            )
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return L("早上好")
        case 12..<18: return L("下午好")
        default: return L("晚上好")
        }
    }

    // MARK: - Bento 磁贴

    private var bento: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let row1 = split(total: w, weights: [1.55, 1])
            let row2 = split(total: w, weights: [1, 1, 1])
            VStack(spacing: spacing) {
                HStack(spacing: spacing) {
                    BentoFeatureTile(
                        label: L("智能扫描"),
                        value: model.scanning && model.junk == 0 ? L("扫描中…") : L("一键扫描"),
                        caption: L("系统垃圾 · 隐私痕迹 · 大文件 · 重复文件"),
                        symbol: "wand.and.stars",
                        colors: TilePalette.violet,
                        artworkSize: 132
                    ) {
                        state.module = .smartCare
                    }
                    .frame(width: row1[0], height: 196)

                    BentoFeatureTile(
                        label: L("磁盘空间"),
                        value: Format.bytes(state.disk.free),
                        caption: L("可用 · 已用 {0}%", [String(describing: (Int(state.disk.usedRatio * 100)))]),
                        symbol: "internaldrive.fill",
                        colors: TilePalette.teal,
                        artworkSize: 110
                    ) {
                        state.module = .spaceLens
                    }
                    .frame(width: row1[1], height: 196)
                }

                HStack(spacing: spacing) {
                    BentoFeatureTile(
                        label: L("系统垃圾"),
                        value: Format.bytes(model.junk),
                        caption: model.scanning && model.junk == 0 ? L("正在扫描…") : L("可清理"),
                        symbol: "bubbles.and.sparkles.fill",
                        colors: TilePalette.green,
                        artworkSize: 104
                    ) {
                        state.module = .cleanup
                    }
                    .frame(width: row2[0], height: 168)

                    BentoFeatureTile(
                        label: L("应用卸载"),
                        value: L("彻底移除"),
                        caption: L("应用本体与残留"),
                        symbol: "trash.slash.fill",
                        colors: TilePalette.orange,
                        artworkSize: 104
                    ) {
                        state.module = .uninstaller
                    }
                    .frame(width: row2[1], height: 168)

                    BentoFeatureTile(
                        label: L("重复文件"),
                        value: L("找出重复"),
                        caption: L("按内容哈希比对"),
                        symbol: "doc.on.doc.fill",
                        colors: TilePalette.blue,
                        artworkSize: 104
                    ) {
                        state.module = .duplicates
                    }
                    .frame(width: row2[2], height: 168)
                }
            }
        }
        .frame(height: 196 + 168 + spacing)
    }

    private func split(total: CGFloat, weights: [CGFloat]) -> [CGFloat] {
        let avail = max(0, total - CGFloat(weights.count - 1) * spacing)
        let sum = max(1, weights.reduce(0, +))
        return weights.map { avail * $0 / sum }
    }

    // MARK: - 最近活动

    private var recentActivity: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(title: L("最近活动"))
                Spacer()
                if !history.records.isEmpty {
                    Button(L("全部记录")) { state.module = .activity }
                        .buttonStyle(GhostButtonStyle(compact: true))
                }
            }

            VStack(spacing: 0) {
                if history.records.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "clock")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textFaint)
                        Text(L("还没有清理记录，完成一次清理后会出现在这里"))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textFaint)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                } else {
                    ForEach(Array(history.records.prefix(4).enumerated()), id: \.element.id) { index, record in
                        HStack(spacing: 11) {
                            Circle()
                                .fill(record.kind == .uninstall ? Theme.warn : Theme.accent)
                                .frame(width: 6, height: 6)
                                .shadow(color: (record.kind == .uninstall ? Theme.warn : Theme.accent).opacity(0.7),
                                        radius: 4)
                            Text(record.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            if record.freed > 0 {
                                Text("+\(Format.bytes(record.freed))")
                                    .font(.numeric(11.5, weight: .semibold))
                                    .foregroundStyle(Theme.accent)
                            }
                            Text(Format.date(record.date))
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textFaint)
                                .frame(width: 96, alignment: .trailing)
                        }
                        .padding(.vertical, 9)
                        if index < min(history.records.count, 4) - 1 {
                            Divider().overlay(Theme.stroke.opacity(0.6))
                        }
                    }
                }
            }
            .card(padding: 18, radius: 18)
        }
    }
}

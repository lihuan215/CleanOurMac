import SwiftUI

@MainActor
final class DashboardModel: ObservableObject {
    @Published var scanning = false
    @Published var junk: Int64 = 0
    @Published var cleaned = false
    @Published var progress: ScanEngine.Progress?

    /// 只扫描“安全 + 默认勾选”的规则，作为体检结果
    func quickScan() async {
        guard !scanning else { return }
        scanning = true
        cleaned = false
        let rules = ScanRule.catalog().filter { $0.risk == .safe && $0.defaultSelected }
        let results = await ScanEngine.scan(rules: rules) { [weak self] progress in
            self?.progress = progress
        }
        junk = results.reduce(0) { $0 + $1.totalSize }
        scanning = false
        progress = nil
    }
}

struct DashboardView: View {
    @StateObject private var model = DashboardModel()
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var history: HistoryStore

    private let spacing: CGFloat = 14

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                bento
                recentActivity
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 28)
        }
        .task {
            if model.junk == 0 && !model.scanning { await model.quickScan() }
        }
        .onChange(of: model.junk) { _, value in
            state.lastJunkSize = value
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
            Button {
                Task { await model.quickScan() }
            } label: {
                Label(model.scanning ? L("分析中…") : L("重新体检"), systemImage: "stethoscope")
            }
            .buttonStyle(GhostButtonStyle(compact: true))
            .disabled(model.scanning)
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
                        value: model.scanning && model.junk == 0 ? L("体检中…") : L("一键体检"),
                        caption: L("系统垃圾 · 隐私痕迹 · 大文件 · 重复文件"),
                        symbol: "wand.and.stars",
                        colors: TilePalette.violet,
                        artworkSize: 132
                    ) {
                        state.module = .smartCare
                    }
                    .frame(width: row1[0], height: 212)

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
                    .frame(width: row1[1], height: 212)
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
                    .frame(width: row2[0], height: 186)

                    BentoFeatureTile(
                        label: L("卸载应用"),
                        value: L("彻底移除"),
                        caption: L("应用本体与残留"),
                        symbol: "trash.slash.fill",
                        colors: TilePalette.orange,
                        artworkSize: 104
                    ) {
                        state.module = .uninstaller
                    }
                    .frame(width: row2[1], height: 186)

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
                    .frame(width: row2[2], height: 186)
                }
            }
        }
        .frame(height: 212 + 186 + spacing)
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
                                .font(.system(size: 10.5))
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

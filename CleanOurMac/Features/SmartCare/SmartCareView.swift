import SwiftUI

/// 智能扫描 Bento 磁贴描述
private struct TileSpec: Identifiable {
    let id: String
    let label: String
    let symbol: String
    let colors: [Color]
    let module: Module

    static let all: [TileSpec] = [
        TileSpec(id: "junk", label: L("系统垃圾"), symbol: "bubbles.and.sparkles.fill",
                 colors: TilePalette.green, module: .cleanup),
        TileSpec(id: "privacy", label: L("隐私痕迹"), symbol: "hand.raised.fill",
                 colors: TilePalette.magenta, module: .privacy),
        TileSpec(id: "large", label: L("大文件"), symbol: "externaldrive.fill",
                 colors: TilePalette.orange, module: .largeFiles),
        TileSpec(id: "duplicates", label: L("重复文件"), symbol: "doc.on.doc.fill",
                 colors: TilePalette.blue, module: .duplicates),
        TileSpec(id: "space", label: L("磁盘空间"), symbol: "internaldrive.fill",
                 colors: TilePalette.teal, module: .spaceLens)
    ]
}

struct SmartCareView: View {
    @StateObject private var model = SmartCareModel()
    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var started = false
    @State private var cleaning = false
    @ObservedObject private var prefs = Preferences.shared
    @State private var pendingConfirm: CleanConfirmRequest?

    private let specs = TileSpec.all
    private let rowHeight: CGFloat = 206
    private let spacing: CGFloat = 14

    private var isDone: Bool {
        model.report != nil
    }

    private var showLanding: Bool {
        !started && !model.hasScanned && !model.scanning
    }

    private var scanOrder: [String] { ["junk", "privacy", "large", "duplicates"] }

    private var activeTileID: String? {
        model.scanning ? model.activeTileID : nil
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if showLanding {
                landing
            } else {
                board
            }
            bottomOrb
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cleanConfirm($pendingConfirm)
    }

    // MARK: - 首屏引导

    private var landing: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(colors: [Color(hex: 0xF25CFF).opacity(0.42), .clear],
                                       center: .center, startRadius: 8, endRadius: 132)
                    )
                    .frame(width: 230, height: 230)
                TileArtwork(symbol: "wand.and.stars", colors: TilePalette.magenta, size: 132, rotation: -8)
            }
            Text(L("智能扫描"))
                .font(.display(32, weight: .bold))
                .foregroundStyle(Theme.text)
                .padding(.top, 4)
            Text(L("一次体检，保持 Mac 清爽、快速、安全"))
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.textDim)
                .padding(.top, 6)

            VStack(spacing: 0) {
                landingPoint(icon: "bubbles.and.sparkles.fill", title: L("扫描系统垃圾与缓存"), colors: TilePalette.green)
                Divider().overlay(Theme.stroke.opacity(0.6)).padding(.leading, 52)
                landingPoint(icon: "hand.raised.fill", title: L("检查隐私痕迹与浏览记录"), colors: TilePalette.orange)
                Divider().overlay(Theme.stroke.opacity(0.6)).padding(.leading, 52)
                landingPoint(icon: "doc.on.doc.fill", title: L("找出大文件与重复文件"), colors: TilePalette.blue)
            }
            .padding(.vertical, 4)
            .frame(width: 316)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Theme.glassFill())
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.glassBorder(), lineWidth: 1)
            )
            .shadow(color: Theme.cardShadow(false), radius: 10, y: 4)
            .padding(.top, 20)
            Spacer(minLength: 0)
        }
        // 为底部悬浮主按钮预留空间，让视觉重心落在可用区域中部偏上
        .padding(.bottom, 116)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func landingPoint(icon: String, title: String, colors: [Color]) -> some View {
        HStack(spacing: 12) {
            TileArtwork(symbol: icon, colors: colors, size: 28, rotation: -6)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.text)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    // MARK: - Bento 结果板

    private var board: some View {
        ScrollView {
            VStack(spacing: 10) {
                boardTopRow
                if isDone { doneHeadline }
                GeometryReader { geo in
                    let w = geo.size.width
                    let w1 = tileWidths(ids: ["junk", "privacy", "large"], total: w,
                                        expandedShare: 0.46, baseWeights: [1, 1, 1])
                    let w2 = tileWidths(ids: ["duplicates", "space"], total: w,
                                        expandedShare: 0.58, baseWeights: [1.35, 1])
                    VStack(spacing: spacing) {
                        HStack(spacing: spacing) {
                            tile(for: specs[0], width: w1[0], height: rowHeight)
                            tile(for: specs[1], width: w1[1], height: rowHeight)
                            tile(for: specs[2], width: w1[2], height: rowHeight)
                        }
                        HStack(spacing: spacing) {
                            tile(for: specs[3], width: w2[0], height: rowHeight)
                            tile(for: specs[4], width: w2[1], height: rowHeight)
                        }
                    }
                }
                .frame(height: rowHeight * 2 + spacing)
                .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.86),
                           value: activeTileID)
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, isDone ? 28 : 104)
        }
    }

    private var boardTopRow: some View {
        HStack(spacing: 10) {
            if model.hasScanned && !model.scanning {
                Button { restartAll() } label: {
                    Label(L("重新开始"), systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }
            Spacer()
            if isDone {
                Button(L("查看记录")) { state.module = .activity }
                    .buttonStyle(GhostButtonStyle(compact: true))
            } else if !model.scanning && !cleaning && model.selectedSize > 0 {
                // 与底部圆形主按钮等价的清理入口，避免窗口底边被移出屏幕时无法操作
                Button(L("清理")) { requestClean() }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
            }
        }
        .frame(height: 30)
    }

    private var doneHeadline: some View {
        VStack(spacing: 5) {
            Text(L("太棒了！你的 Mac 状态很好"))
                .font(.display(24, weight: .bold))
                .foregroundStyle(Theme.text)
            if let report = model.report {
                Text(L("本次释放 {0}，清理 {1} 项", [String(describing: (Format.bytes(report.freed))), String(describing: (report.removedCount))]))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textDim)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }

    private func tileWidths(ids: [String], total: CGFloat,
                            expandedShare: CGFloat, baseWeights: [CGFloat]) -> [CGFloat] {
        let avail = max(0, total - CGFloat(ids.count - 1) * spacing)
        guard let active = activeTileID, ids.contains(active) else {
            let sum = max(1, baseWeights.reduce(0, +))
            return baseWeights.map { avail * $0 / sum }
        }
        let rest = avail * (1 - expandedShare) / CGFloat(max(1, ids.count - 1))
        return ids.map { $0 == active ? avail * expandedShare : rest }
    }

    private func isScannedBefore(_ id: String) -> Bool {
        guard model.scanning, let active = activeTileID,
              let activeIndex = scanOrder.firstIndex(of: active),
              let index = scanOrder.firstIndex(of: id) else { return false }
        return index < activeIndex
    }

    private func scanHeadline(_ id: String) -> String {
        switch id {
        case "junk": return L("正在扫描系统垃圾…")
        case "privacy": return L("正在检查隐私痕迹…")
        case "large": return L("正在查找大文件…")
        case "duplicates": return L("正在比对重复文件…")
        default: return L("正在扫描…")
        }
    }

    @ViewBuilder
    private func tile(for spec: TileSpec, width: CGFloat, height: CGFloat) -> some View {
        if model.scanning {
            if spec.id == activeTileID {
                ScanningTile(spec: spec, progress: model.progress, headline: scanHeadline(spec.id))
                    .frame(width: width, height: height)
            } else if spec.id == "space" {
                spaceTile(spec: spec)
                    .frame(width: width, height: height)
            } else {
                WaitingTile(spec: spec, done: isScannedBefore(spec.id), text: nil)
                    .frame(width: width, height: height)
            }
        } else if spec.id == "space" {
            spaceTile(spec: spec)
                .frame(width: width, height: height)
        } else if let item = model.items.first(where: { $0.id == spec.id }) {
            resultTile(spec: spec, item: item)
                .frame(width: width, height: height)
        } else {
            WaitingTile(spec: spec, done: false, text: L("未扫描"))
                .frame(width: width, height: height)
        }
    }

    private func resultTile(spec: TileSpec, item: SmartCareItem) -> some View {
        let cleaned = model.cleanedFreed[spec.id] ?? 0
        let isCleaned = cleaned > 0 && item.size == 0
        let isEmpty = item.size == 0 && cleaned == 0
        let value = isCleaned
            ? Format.bytes(cleaned)
            : (isEmpty ? (item.safe ? L("0 字节") : "—") : Format.bytes(item.size))
        let caption = isCleaned
            ? L("已清理")
            : (isEmpty ? (item.safe ? L("非常干净") : L("无需处理"))
                       : (item.safe ? L("可清理") : L("需要你确认")))

        return BentoResultTile(
            label: spec.label,
            symbol: spec.symbol,
            colors: spec.colors,
            value: value,
            caption: caption,
            completed: (isCleaned || (isEmpty && item.safe)) ? true : nil,
            selectable: item.safe && item.size > 0,
            selected: model.isSelected(item),
            onToggle: { model.toggle(item) },
            onOpen: { state.module = spec.module },
            openTitle: L("查看")
        )
    }

    private func spaceTile(spec: TileSpec) -> some View {
        BentoResultTile(
            label: spec.label,
            symbol: spec.symbol,
            colors: spec.colors,
            value: Format.bytes(state.disk.free),
            caption: L("可用 · 已用 {0}%", [String(describing: (Int(state.disk.usedRatio * 100)))]),
            completed: nil,
            selectable: false,
            selected: false,
            onToggle: {},
            onOpen: { state.module = .spaceLens },
            openTitle: L("分析")
        )
    }

    // MARK: - 底部圆形主按钮

    @ViewBuilder
    private var bottomOrb: some View {
        if !isDone {
            Group {
                if showLanding {
                    ActionOrb(title: L("扫描")) { startScan() }
                } else if model.scanning {
                    ActionOrb(title: L("停止"), busy: true) { model.cancelScan() }
                } else if cleaning {
                    ActionOrb(title: L("清理中"), busy: true) {}
                } else if model.selectedSize > 0 {
                    ActionOrb(title: L("清理")) { requestClean() }
                } else {
                    ActionOrb(title: L("重新扫描")) { rerun() }
                }
            }
            .padding(.bottom, 2)
        }
    }

    private func startScan() {
        started = true
        Task { await model.scan() }
    }

    private func rerun() {
        model.reset()
        started = true
        Task { await model.scan() }
    }

    private func restartAll() {
        model.reset()
        started = false
    }

    private func requestClean() {
        guard model.selectedSize > 0, !cleaning else { return }
        let execute = { runClean() }
        guard prefs.confirmBeforeClean else {
            execute()
            return
        }
        var message = L("将清理 {0} 项，约 {1}。", [String(describing: (model.selectedCount)), String(describing: (Format.bytes(model.selectedSize)))])
        if model.selectedContainsTrash {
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
}

// MARK: - 结果磁贴

private struct BentoResultTile: View {
    let label: String
    let symbol: String
    let colors: [Color]
    let value: String
    let caption: String
    var completed: Bool?
    var selectable: Bool
    var selected: Bool
    let onToggle: () -> Void
    let onOpen: () -> Void
    var openTitle: String = L("查看")

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 右上角出血的大号光泽图标
            TileArtwork(symbol: symbol, colors: colors, size: 130, rotation: -10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: 28, y: -20)

            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.96))

                Spacer(minLength: 4)

                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(value)
                            .font(.display(28, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                            .contentTransition(.numericText())
                            .animation(Motion.easeOut(0.35, reduceMotion: reduceMotion), value: value)
                        HStack(spacing: 4) {
                            if completed == true {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(Color(hex: 0xA8FFC4))
                            }
                            Text(caption)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if selectable {
                        Button(action: onToggle) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.white.opacity(selected ? 1 : 0.75))
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(selected ? L("取消选择 {0}", [String(describing: (label))]) : L("选择 {0}", [String(describing: (label))])))
                    }
                    Button(action: onOpen) {
                        Text(openTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.96))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.white.opacity(hovering ? 0.28 : 0.18)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .background(BentoTileBackground(colors: colors, radius: 24))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(hovering ? 0.40 : 0), lineWidth: 1.5)
        )
        .scaleEffect(hovering ? 1.012 : 1)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.16), value: hovering)
        // 用 contain 而不是 ignore：保留内嵌「选择 / 查看」按钮的 VoiceOver 可达性
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(L("{0}，{1}，{2}", [String(describing: (label)), String(describing: (value)), String(describing: (caption))])))
    }
}

// MARK: - 扫描中的展开磁贴

private struct ScanningTile: View {
    let spec: TileSpec
    let progress: Double
    let headline: String

    var body: some View {
        ZStack {
            TileArtwork(symbol: spec.symbol, colors: spec.colors, size: 150, rotation: -10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .offset(x: 44)

            VStack(spacing: 6) {
                Text(headline)
                    .font(.display(21, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .shadow(color: .black.opacity(0.20), radius: 4, y: 2)
                Spacer(minLength: 0)
                VStack(spacing: 8) {
                    Text(L("{0}% · 正在深度检查，可随时停止", [String(describing: (Int(min(1, max(0, progress)) * 100)))]))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.24))
                            Capsule()
                                .fill(Color.white.opacity(0.92))
                                .frame(width: max(4, geo.size.width * min(1, max(0, progress))))
                                .animation(.easeOut(duration: 0.3), value: progress)
                        }
                    }
                    .frame(width: 190, height: 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .background(BentoTileBackground(colors: spec.colors, radius: 24))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(headline))
    }
}

// MARK: - 等待 / 未扫描磁贴

private struct WaitingTile: View {
    let spec: TileSpec
    let done: Bool
    let text: String?

    var body: some View {
        ZStack(alignment: .topLeading) {
            TileArtwork(symbol: spec.symbol, colors: spec.colors, size: 104, rotation: -10)
                .opacity(0.38)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: 24, y: -14)

            VStack(alignment: .leading, spacing: 0) {
                Text(spec.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                HStack(spacing: 5) {
                    if done && text == nil {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color(hex: 0xA8FFC4))
                    }
                    Text(text ?? (done ? L("已检查") : L("等待中…")))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .background(BentoTileBackground(colors: spec.colors, radius: 24).opacity(0.62))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.black.opacity(0.20))
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L("{0}，{1}", [String(describing: (spec.label)), String(describing: (text ?? (done ? L("已检查") : L("等待中"))))])))
    }
}

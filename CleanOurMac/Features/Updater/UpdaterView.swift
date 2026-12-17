import SwiftUI
import AppKit

@MainActor
final class UpdaterModel: ObservableObject {
    enum Filter: String, CaseIterable, Identifiable {
        case all, available, upToDate, unknown

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return L("全部")
            case .available: return L("可更新")
            case .upToDate: return L("已是最新")
            case .unknown: return L("无法检查")
            }
        }
    }

    struct StoreDownloadState: Equatable {
        enum Phase: Equatable {
            case downloading
            case starting
            case paused
            case waiting
        }
        var phase: Phase
        var percent: Double?
        var remaining: TimeInterval?
    }

    @Published var updates: [AppUpdate] = []
    @Published var filter: Filter = .all
    @Published var checking = false
    @Published var checked = false
    @Published var done = 0
    @Published var total = 0
    @Published var lastCheck: Date?
    @Published var downloadingID: String?
    @Published var togglingID: String?
    @Published var storeProgress: [String: StoreDownloadState] = [:]

    private var progressTask: Task<Void, Never>?
    private var samples: [String: (percent: Double, date: Date, rate: Double)] = [:]

    var filtered: [AppUpdate] {
        switch filter {
        case .all: return updates
        case .available: return updates.filter { $0.isAvailable }
        case .upToDate: return updates.filter { isUpToDate($0) }
        case .unknown: return updates.filter { $0.note != nil }
        }
    }

    func count(for filter: Filter) -> Int {
        switch filter {
        case .all: return updates.count
        case .available: return updates.filter { $0.isAvailable }.count
        case .upToDate: return updates.filter { isUpToDate($0) }.count
        case .unknown: return updates.filter { $0.note != nil }.count
        }
    }

    private func isUpToDate(_ update: AppUpdate) -> Bool {
        if case .upToDate = update.status { return true }
        return false
    }

    func check() async {
        guard !checking else { return }
        checking = true
        checked = false
        updates = []
        done = 0
        total = 0

        let apps = await Task.detached(priority: .userInitiated) {
            AppScanner.installedApps()
        }.value
        total = apps.count

        let found = await UpdateChecker.check(apps: apps) { [weak self] done, _ in
            self?.done = done
        }

        updates = found
        filter = found.contains(where: { $0.isAvailable }) ? .available : .all
        checking = false
        checked = true
        lastCheck = Date()

        let snapshot = await AppStoreAutomation.progressSnapshot()
        syncStoreProgress(snapshot)
        if !storeProgress.isEmpty {
            startProgressMonitoring()
        }
    }

    func openUpdate(_ update: AppUpdate, notify: @escaping (String) -> Void) {
        guard let url = update.downloadURL else { return }
        if !UpdateDownloader.isDirectPackage(url) {
            openAppStoreUpdate(update, url: url, notify: notify)
            return
        }
        // 无法校验（缺少签名或非 HTTPS）的直链不自动下载落盘，交给系统浏览器
        guard url.scheme?.lowercased() == "https", let signature = update.downloadSignature else {
            NSWorkspace.shared.open(url)
            notify(L("该更新包缺少签名校验或不是 HTTPS 链接，已改为在浏览器中打开"))
            return
        }

        downloadingID = update.id
        Task {
            defer { downloadingID = nil }
            let result = await UpdateDownloader.download(
                url, signature: signature, app: update.app
            )
            switch result {
            case let .saved(file):
                NSWorkspace.shared.activateFileViewerSelecting([file])
            case let .rejected(reason):
                // 校验失败既不落盘也不打开，只把原因告诉用户
                notify(reason)
            case .failed:
                // 下载失败时退回打开链接，不把用户堵在这里
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// 后台触发 App Store 更新，并在模块内跟踪下载进度
    private func openAppStoreUpdate(_ update: AppUpdate, url: URL, notify: @escaping (String) -> Void) {
        downloadingID = update.id
        Task {
            defer { downloadingID = nil }
            let outcome = await AppStoreAutomation.startUpdate(
                storeName: update.storeName, fallbackName: update.app.name
            )
            switch outcome {
            case .clicked:
                notify(L("已在后台开始更新"))
                let snapshot = await AppStoreAutomation.progressSnapshot()
                syncStoreProgress(snapshot)
                startProgressMonitoring()
            case .alreadyUpToDate:
                notify(L("该应用已是最新版本"))
                Task { await self.check() }
            case .needsPermission:
                notify(L("已打开 App Store，授予辅助功能权限后可自动点击「更新」"))
            case .notFound, .failed:
                AppStoreAutomation.presentUpdatesPage()
                notify(L("未能自动触发更新，已在 App Store 中打开更新页"))
            }
        }
    }

    /// 点击进度环：下载中则暂停，已暂停则继续
    func toggleStoreProgress(_ update: AppUpdate, notify: @escaping (String) -> Void) {
        guard let current = storeProgress[update.id], togglingID == nil else { return }
        guard current.phase == .downloading || current.phase == .paused else { return }
        let shouldPause = current.phase == .downloading
        togglingID = update.id
        Task {
            defer { togglingID = nil }
            if shouldPause {
                let ok = await AppStoreAutomation.pauseUpdate(
                    storeName: update.storeName, fallbackName: update.app.name
                )
                let snapshot = await AppStoreAutomation.progressSnapshot()
                syncStoreProgress(snapshot)
                if !ok {
                    notify(L("暂停失败，请稍后重试"))
                }
            } else {
                let outcome = await AppStoreAutomation.startUpdate(
                    storeName: update.storeName, fallbackName: update.app.name
                )
                let snapshot = await AppStoreAutomation.progressSnapshot()
                syncStoreProgress(snapshot)
                switch outcome {
                case .clicked:
                    break
                case .alreadyUpToDate:
                    notify(L("该应用已是最新版本"))
                    Task { await self.check() }
                case .needsPermission:
                    notify(L("已打开 App Store，授予辅助功能权限后可自动点击「更新」"))
                case .notFound, .failed:
                    notify(L("继续更新失败，请在 App Store 中手动操作"))
                }
            }
            if !storeProgress.isEmpty {
                startProgressMonitoring()
            }
        }
    }

    private func startProgressMonitoring() {
        guard progressTask == nil else { return }
        progressTask = Task {
            while !Task.isCancelled {
                let snapshot = await AppStoreAutomation.progressSnapshot()
                syncStoreProgress(snapshot)
                if storeProgress.isEmpty {
                    // 下载结束或商店被切走，结束轮询，等下次触发或重新检查
                    progressTask = nil
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func syncStoreProgress(_ snapshot: AppStoreAutomation.Snapshot) {
        let now = Date()
        var next: [String: StoreDownloadState] = [:]
        var active: Set<String> = []

        for update in updates where update.isAvailable {
            guard let storeName = update.storeName else { continue }
            let key = AppStoreAutomation.normalizeName(storeName)
            if let status = snapshot.rows[key] {
                switch status.phase {
                case let .downloading(percent):
                    active.insert(update.id)
                    next[update.id] = StoreDownloadState(
                        phase: .downloading,
                        percent: percent,
                        remaining: updateRemaining(id: update.id, percent: percent, now: now)
                    )
                case .starting:
                    active.insert(update.id)
                    next[update.id] = StoreDownloadState(phase: .starting, percent: nil, remaining: nil)
                case .paused:
                    active.insert(update.id)
                    next[update.id] = StoreDownloadState(
                        phase: .paused,
                        percent: samples[update.id]?.percent,
                        remaining: nil
                    )
                case .waiting:
                    active.insert(update.id)
                    next[update.id] = StoreDownloadState(phase: .waiting, percent: nil, remaining: nil)
                case .notStarted:
                    samples.removeValue(forKey: update.id)
                case .installed:
                    samples.removeValue(forKey: update.id)
                }
            } else if isInstalledVersionUpToDate(update) {
                // 已安装的版本追上了商店版本，说明更新完成
                samples.removeValue(forKey: update.id)
            } else if let previous = storeProgress[update.id] {
                // App Store 退出、窗口关闭或更新页还在加载：保留之前的状态，进行中的任务显示为可继续
                active.insert(update.id)
                next[update.id] = StoreDownloadState(
                    phase: .paused,
                    percent: previous.percent ?? samples[update.id]?.percent,
                    remaining: nil
                )
            }
        }

        for id in samples.keys where !active.contains(id) {
            samples.removeValue(forKey: id)
        }
        storeProgress = next
    }

    private func isInstalledVersionUpToDate(_ update: AppUpdate) -> Bool {
        guard let latest = update.latestVersion,
              let installed = AppScanner.readApp(update.app.url)?.version else { return false }
        return !VersionCompare.isNewer(latest, than: installed)
    }

    /// 根据百分比变化速度估算剩余时间
    private func updateRemaining(id: String, percent: Double, now: Date) -> TimeInterval? {
        guard let sample = samples[id] else {
            samples[id] = (percent, now, 0)
            return nil
        }
        if percent > sample.percent + 0.01 {
            let delta = now.timeIntervalSince(sample.date)
            if delta > 0.5 {
                let instant = (percent - sample.percent) / delta
                let rate = sample.rate > 0 ? sample.rate * 0.7 + instant * 0.3 : instant
                samples[id] = (percent, now, rate)
            } else {
                samples[id] = (percent, sample.date, sample.rate)
            }
        }
        guard let rate = samples[id]?.rate, rate > 0 else { return nil }
        return max(0, (100 - percent) / rate)
    }
}

struct UpdaterView: View {
    @StateObject private var model = UpdaterModel()
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            content
        }
        .task {
            if !model.checked && !model.checking { await model.check() }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("应用更新"))
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("检查 App Store 与 Sparkle 分发的应用是否有新版本"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            if model.checking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.total > 0 ? "\(model.done)/\(model.total)" : L("正在读取应用…"))
                        .font(.numeric(10.5))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            Button {
                Task { await model.check() }
            } label: {
                Label(model.checking ? L("检查中…") : L("重新检查"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(GhostButtonStyle(compact: true))
            .disabled(model.checking)
        }
        .padding(.horizontal, 26)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private var content: some View {
        if model.checking && model.updates.isEmpty {
            VStack(spacing: 14) {
                if model.total > 0 {
                    ProgressView(value: Double(model.done), total: Double(model.total))
                        .progressViewStyle(.linear)
                        .tint(Theme.accent)
                        .frame(width: 240)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(L("正在逐个查询版本信息，应用较多时需要一点时间"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(spacing: 14) {
                    summaryRow

                    if model.filtered.isEmpty {
                        EmptyHint(symbol: model.filter == .available ? "checkmark.seal" : "tray",
                                  title: model.filter == .available ? L("所有应用都是最新版本") : L("这里没有应用"),
                                  detail: model.filter == .available
                                    ? L("已安装应用的版本与官方发布一致")
                                    : L("切换上方的分组查看其他检查结果"))
                            .frame(height: 190)
                    } else {
                        listCard
                    }

                    footnote
                }
                .padding(22)
            }
        }
    }

    private var summaryRow: some View {
        HStack(spacing: 8) {
            ForEach(UpdaterModel.Filter.allCases) { filter in
                chip(filter)
            }
            Spacer()
            if let last = model.lastCheck {
                Text(L("上次检查 {0}", [String(describing: (timeText(last)))]))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
            }
        }
    }

    private func chip(_ filter: UpdaterModel.Filter) -> some View {
        let selected = model.filter == filter
        return Button {
            model.filter = filter
        } label: {
            HStack(spacing: 6) {
                Text(filter.title)
                    .font(.system(size: 11.5, weight: .medium))
                Text("\(model.count(for: filter))")
                    .font(.numeric(10, weight: .semibold))
                    .foregroundStyle(selected ? Theme.accent : Theme.textFaint)
            }
            .foregroundStyle(selected ? Theme.text : Theme.textDim)
            .padding(.horizontal, 11)
            .padding(.vertical, 5.5)
            .background(
                Capsule().fill(selected ? Theme.surface(0.12) : Theme.surface(0.04))
            )
            .overlay(
                Capsule().strokeBorder(selected ? Theme.accent.opacity(0.45) : Theme.stroke, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var listCard: some View {
        LazyVStack(spacing: 1) {
            ForEach(model.filtered) { update in
                row(update)
            }
        }
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
    }

    private func row(_ update: AppUpdate) -> some View {
        HStack(spacing: 11) {
            AppIcon(url: update.app.url, size: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(update.app.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)

                HStack(spacing: 7) {
                    Text(L("当前 {0}", [String(describing: (update.app.version))]))
                        .font(.numeric(9.5))
                        .foregroundStyle(Theme.textFaint)
                    if let latest = update.latestVersion {
                        Text("→ \(latest)")
                            .font(.numeric(9.5, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    if let note = update.note {
                        Text(note)
                            .font(.system(size: 9.5))
                            .foregroundStyle(Theme.textFaint)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            trailing(update)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6.5)
    }

    @ViewBuilder
    private func trailing(_ update: AppUpdate) -> some View {
        switch update.status {
        case .available:
            if let progress = model.storeProgress[update.id] {
                downloadProgress(progress, update: update)
            } else if update.downloadURL != nil {
                if model.downloadingID == update.id {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(update.storeName != nil ? L("启动中…") : L("下载中…"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textFaint)
                    }
                } else {
                    Button(L("更新")) {
                        model.openUpdate(update) { state.showToast($0) }
                    }
                    .buttonStyle(StoreActionPillStyle())
                    .disabled(model.downloadingID != nil)
                }
            } else {
                Tag(text: L("有新版"), color: Theme.accent)
            }
        case .upToDate:
            Tag(text: L("已是最新"), color: Theme.accent)
        case .unknown:
            Tag(text: L("无法检查"), color: Theme.textFaint)
        }
    }

    @ViewBuilder
    private func downloadProgress(_ progress: UpdaterModel.StoreDownloadState, update: AppUpdate) -> some View {
        switch progress.phase {
        case .starting, .waiting:
            HStack(spacing: 8) {
                Text(progressLabel(progress))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
                ProgressView().controlSize(.mini)
            }
            .frame(width: 168, alignment: .trailing)
        case .downloading:
            HStack(spacing: 8) {
                Text(progressLabel(progress))
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textDim)
                    .lineLimit(1)
                    .frame(width: 128, alignment: .trailing)
                Button {
                    model.toggleStoreProgress(update) { state.showToast($0) }
                } label: {
                    UpdateRing(percent: progress.percent ?? 0)
                        .opacity(model.togglingID == update.id ? 0.5 : 1)
                }
                .buttonStyle(.plain)
                .disabled(model.togglingID == update.id)
                .help(L("暂停更新"))
                .accessibilityLabel(L("暂停更新"))
            }
            .frame(width: 168, alignment: .trailing)
        case .paused:
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Button {
                    model.toggleStoreProgress(update) { state.showToast($0) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L("继续"))
                            .fixedSize()
                    }
                    .fixedSize()
                }
                .buttonStyle(StoreActionPillStyle())
                .disabled(model.togglingID == update.id)
                .opacity(model.togglingID == update.id ? 0.5 : 1)
                .help(L("继续更新"))
                .accessibilityLabel(L("继续更新"))
            }
            .frame(width: 168, alignment: .trailing)
        }
    }

    private func progressLabel(_ progress: UpdaterModel.StoreDownloadState) -> String {
        switch progress.phase {
        case .starting:
            return L("准备下载…")
        case .waiting:
            return L("等待中…")
        case .paused:
            if let percent = progress.percent {
                return L("已暂停 {0}%", [String(format: "%.0f", percent)])
            }
            return L("已暂停")
        case .downloading:
            let percent = String(format: "%.0f%%", progress.percent ?? 0)
            if let remaining = progress.remaining {
                return "\(percent) · \(L("剩余 {0}", [durationText(remaining)]))"
            }
            return L("下载中 {0}", [percent])
        }
    }

    private func durationText(_ seconds: TimeInterval) -> String {
        let total = max(1, Int(seconds.rounded(.up)))
        if total >= 3600 {
            return L("{0} 小时 {1} 分", [String(total / 3600), String((total % 3600) / 60)])
        }
        if total >= 60 {
            return L("{0} 分 {1} 秒", [String(total / 60), String(total % 60)])
        }
        return L("{0} 秒", [String(total)])
    }

    private var footnote: some View {
        Text(L("只检查 App Store 与 Sparkle 分发的应用；从官网或其他渠道安装的应用会显示为无法检查，可在应用内手动更新。"))
            .font(.system(size: 10))
            .foregroundStyle(Theme.textFaint)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

/// App Store 风格的浅色胶囊按钮（更新 / 继续）
private struct StoreActionPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(Theme.surface(configuration.isPressed ? 0.2 : 0.11))
            )
            .overlay(
                Capsule().strokeBorder(Theme.surface(0.08), lineWidth: 1)
            )
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// App Store 风格的圆形进度环：外圈进度 + 中间暂停图标，点击即可暂停
private struct UpdateRing: View {
    let percent: Double

    private var fraction: CGFloat {
        CGFloat(min(max(percent, 0), 100) / 100)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.surface(0.14), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.4), value: fraction)
            Image(systemName: "pause.fill")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Theme.accent)
        }
        .frame(width: 26, height: 26)
        .contentShape(Circle())
    }
}

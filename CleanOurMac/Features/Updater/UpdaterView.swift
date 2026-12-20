import SwiftUI
import AppKit

@MainActor
final class UpdaterModel: ObservableObject {
    enum Filter: String, CaseIterable, Identifiable {
        case all, available, upToDate, unknown, ignored

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return L("全部")
            case .available: return L("可更新")
            case .upToDate: return L("已是最新")
            case .unknown: return L("无法检查")
            case .ignored: return L("已忽略")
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
    @Published var batchActive = false
    @Published var batchProgress = ""
    @Published var batchDone = 0
    @Published var batchTotal = 0
    @Published private(set) var ignoredKeys: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: "ignoredUpdateKeys") ?? []
    )

    private var progressTask: Task<Void, Never>?
    /// 刚打开 App Store 更新页时列表可能还没加载完，在此之前允许空快照继续轮询
    private var progressWaitDeadline: Date?
    private var samples: [String: (percent: Double, date: Date, rate: Double)] = [:]
    /// 已触发过“更新完成后刷新”的任务，避免轮询期间重复刷新
    private var refreshedAfterUpdate: Set<String> = []

    private func ignoreKey(_ update: AppUpdate) -> String {
        "\(update.app.bundleID)@\(update.latestVersion ?? "")"
    }

    func isIgnored(_ update: AppUpdate) -> Bool {
        ignoredKeys.contains(ignoreKey(update))
    }

    func ignore(_ update: AppUpdate) {
        ignoredKeys.insert(ignoreKey(update))
        UserDefaults.standard.set(Array(ignoredKeys), forKey: "ignoredUpdateKeys")
    }

    func unignore(_ update: AppUpdate) {
        ignoredKeys.remove(ignoreKey(update))
        UserDefaults.standard.set(Array(ignoredKeys), forKey: "ignoredUpdateKeys")
    }

    private func matches(_ filter: Filter, _ update: AppUpdate) -> Bool {
        switch filter {
        case .all:
            return true
        case .available:
            return update.isAvailable && !isIgnored(update)
        case .upToDate:
            return isUpToDate(update) && !isIgnored(update)
        case .unknown:
            return update.note != nil && !isIgnored(update)
        case .ignored:
            return isIgnored(update)
        }
    }

    var filtered: [AppUpdate] {
        updates.filter { matches(filter, $0) }
    }

    func count(for filter: Filter) -> Int {
        updates.filter { matches(filter, $0) }.count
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
        let availableCount = found.filter { $0.isAvailable }.count
        UserDefaults.standard.set(availableCount, forKey: "lastKnownUpdateCount")
        filter = availableCount > 0 ? .available : .all
        checking = false
        checked = true
        lastCheck = Date()

        let snapshot = await AppStoreAutomation.progressSnapshot()
        syncStoreProgress(snapshot)
        if !storeProgress.isEmpty {
            startProgressMonitoring()
        }
    }

    /// 可一键更新的应用（未忽略的可用更新）
    var batchCandidates: [AppUpdate] {
        updates.filter { $0.isAvailable && !isIgnored($0) }
    }

    /// 顺序更新全部可用应用：
    /// - Sparkle 直链在验签后下载到“下载”目录
    /// - App Store 应用通过商店更新页逐个触发
    func updateAll(notify: @escaping (String) -> Void) async {
        guard !batchActive, !checking else { return }
        let pending = batchCandidates
        guard !pending.isEmpty else {
            notify(L("没有可更新的应用"))
            return
        }
        batchActive = true
        batchTotal = pending.count
        batchDone = 0
        defer {
            batchActive = false
            batchProgress = ""
        }

        var downloaded = 0
        var storeTriggered = 0
        var storeManual = 0
        var openedStorePage = false
        var failures = 0
        var needsPermission = false

        for update in pending {
            if Task.isCancelled { break }
            batchProgress = L("正在处理 {0}（{1}/{2}）", [
                update.app.name,
                String(describing: (batchDone + 1)),
                String(describing: (batchTotal))
            ])

            if let url = update.downloadURL, UpdateDownloader.isDirectPackage(url),
               url.scheme?.lowercased() == "https", let signature = update.downloadSignature {
                downloadingID = update.id
                let result = await UpdateDownloader.download(url, signature: signature, app: update.app)
                downloadingID = nil
                switch result {
                case .saved:
                    downloaded += 1
                case let .rejected(reason):
                    failures += 1
                    notify(reason)
                case .failed:
                    failures += 1
                }
            } else if update.storeName != nil {
                if Preferences.shared.appStoreAutoUpdate {
                    let outcome = await AppStoreAutomation.startUpdate(
                        storeName: update.storeName, fallbackName: update.app.name, timeout: 12
                    )
                    switch outcome {
                    case .clicked, .alreadyUpToDate:
                        storeTriggered += 1
                    case .needsPermission:
                        needsPermission = true
                    case .notFound, .failed:
                        failures += 1
                    }
                    if needsPermission { break }
                } else {
                    if !openedStorePage {
                        AppStoreAutomation.presentUpdatesPage()
                        openedStorePage = true
                    }
                    storeManual += 1
                }
            } else {
                failures += 1
            }
            batchDone += 1
        }

        if needsPermission {
            notify(L("批量更新已暂停：请授予辅助功能权限并重启 CleanOurMac 后再试"))
            return
        }
        let snapshot = await AppStoreAutomation.progressSnapshot()
        syncStoreProgress(snapshot)
        if !storeProgress.isEmpty { startProgressMonitoring() }
        let summary = L("批量更新完成：已下载 {0} 个安装包，商店触发 {1} 个，商店待手动 {2} 个，失败 {3} 个", [
            String(describing: (downloaded)),
            String(describing: (storeTriggered)),
            String(describing: (storeManual)),
            String(describing: (failures))
        ])
        HistoryStore.shared.append(ActivityRecord(
            kind: .updater,
            title: L("批量更新应用"),
            detail: summary,
            freed: 0,
            itemCount: downloaded + storeTriggered
        ))
        notify(summary)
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
                HistoryStore.shared.append(ActivityRecord(
                    kind: .updater,
                    title: L("下载更新 {0}", [String(describing: (update.app.name))]),
                    detail: L("{0} → {1}，已保存到下载目录", [
                        String(describing: (update.app.version)),
                        String(describing: (update.latestVersion ?? ""))
                    ]),
                    freed: 0,
                    itemCount: 1
                ))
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
        // 默认尝试静默更新（后台点击 App Store 的「更新」按钮并同步进度）；
        // 仅在用户手动关闭自动点击时退化为只打开 App Store 更新页
        guard Preferences.shared.appStoreAutoUpdate else {
            AppStoreAutomation.presentUpdatesPage()
            notify(L("已打开 App Store 更新页，请手动点击「更新」"))
            startStoreSync(waitForRows: true)
            return
        }
        downloadingID = update.id
        Task {
            defer { downloadingID = nil }
            let outcome = await AppStoreAutomation.startUpdate(
                storeName: update.storeName, fallbackName: update.app.name
            )
            switch outcome {
            case .clicked:
                notify(L("已在后台开始更新"))
                HistoryStore.shared.append(ActivityRecord(
                    kind: .updater,
                    title: L("触发更新 {0}", [String(describing: (update.app.name))]),
                    detail: L("{0} → {1}，已在 App Store 中开始更新", [
                        String(describing: (update.app.version)),
                        String(describing: (update.latestVersion ?? ""))
                    ]),
                    freed: 0,
                    itemCount: 1
                ))
                let snapshot = await AppStoreAutomation.progressSnapshot()
                syncStoreProgress(snapshot)
                startProgressMonitoring()
            case .alreadyUpToDate:
                notify(L("该应用已是最新版本"))
                Task { await self.check() }
            case .needsPermission:
                notify(L("需要辅助功能权限才能自动更新，请在系统设置中授权并重启 CleanOurMac"))
            case .notFound, .failed:
                notify(L("未能自动触发更新，请在 App Store 中手动更新"))
                startStoreSync(waitForRows: true)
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
                    notify(L("需要辅助功能权限才能自动更新，请在系统设置中授权并重启 CleanOurMac"))
                case .notFound, .failed:
                    notify(L("继续更新失败，请在 App Store 中手动操作"))
                }
            }
            if !storeProgress.isEmpty {
                startProgressMonitoring()
            }
        }
    }

    /// 打开 App Store 更新页后同步一次状态并开始轮询；waitForRows 用于等待商店刚打开时列表加载
    private func startStoreSync(waitForRows: Bool = false) {
        if waitForRows {
            progressWaitDeadline = Date().addingTimeInterval(12)
        }
        Task {
            let snapshot = await AppStoreAutomation.progressSnapshot()
            syncStoreProgress(snapshot)
            if !storeProgress.isEmpty || waitForRows {
                startProgressMonitoring()
            } else {
                progressWaitDeadline = nil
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
                    // 刚打开商店时列表尚未加载完，宽限一段时间再结束轮询
                    if let deadline = progressWaitDeadline, Date() < deadline {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        continue
                    }
                    // 下载结束或商店被切走，结束轮询，等下次触发或重新检查
                    progressWaitDeadline = nil
                    progressTask = nil
                    return
                }
                progressWaitDeadline = nil
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func syncStoreProgress(_ snapshot: AppStoreAutomation.Snapshot) {
        let now = Date()
        var next: [String: StoreDownloadState] = [:]
        var active: Set<String> = []
        var completed: Set<String> = []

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
                    completed.insert(update.id)
                }
            } else if isInstalledVersionUpToDate(update) {
                // 已安装的版本追上了商店版本，说明更新完成
                samples.removeValue(forKey: update.id)
                completed.insert(update.id)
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

        let toRefresh = completed.filter { refreshedAfterUpdate.insert($0).inserted }
        if !toRefresh.isEmpty {
            Task { await self.refreshRows(toRefresh) }
        }
    }

    /// 更新完成后重新读取应用版本并刷新列表行（否则旧版本号会一直留在列表里）
    private func refreshRows(_ ids: Set<String>) async {
        for id in ids {
            guard let index = updates.firstIndex(where: { $0.id == id }) else { continue }
            let app = updates[index].app
            guard let reread = AppScanner.readApp(app.url) else { continue }
            var updatedApp = reread
            updatedApp.size = app.size
            guard let fresh = await UpdateChecker.recheck(updatedApp) else { continue }
            if let currentIndex = updates.firstIndex(where: { $0.id == id }) {
                updates[currentIndex] = fresh
            }
        }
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
    @State private var notesUpdate: AppUpdate?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            content
        }
        .task {
            if !model.checked && !model.checking { await model.check() }
        }
        .sheet(item: $notesUpdate) { update in
            releaseNotesSheet(update)
        }
    }

    private func releaseNotesSheet(_ update: AppUpdate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                AppIcon(url: update.app.url, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(update.app.name)
                        .font(.display(15, weight: .bold))
                        .foregroundStyle(Theme.text)
                    if let latest = update.latestVersion {
                        Text(L("版本 {0}", [String(describing: (latest))]))
                            .font(.numeric(10.5))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
                Spacer()
                Button(L("关闭")) { notesUpdate = nil }
                    .buttonStyle(GhostButtonStyle(compact: true))
            }
            Divider().overlay(Theme.stroke)
            ScrollView {
                Text(update.releaseNotes ?? L("该应用没有提供更新说明"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
        .frame(width: 460, height: 340)
        .background(Theme.background)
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
            } else if model.batchActive {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("\(model.batchDone)/\(model.batchTotal) · \(model.batchProgress)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textDim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else if !model.batchCandidates.isEmpty {
                Button {
                    Task { await model.updateAll { state.showToast($0) } }
                } label: {
                    Label(L("全部更新"), systemImage: "arrow.down.circle")
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))
                .disabled(model.downloadingID != nil)
                .help(L("依次更新所有可用应用：Sparkle 应用会下载到“下载”目录，App Store 应用会打开商店更新页"))
            }
            Button {
                Task { await model.check() }
            } label: {
                Label(model.checking ? L("检查中…") : L("重新检查"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(GhostButtonStyle(compact: true))
            .disabled(model.checking || model.batchActive)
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
                                    : (model.filter == .ignored ? L("被忽略的更新会显示在这里，可随时取消忽略") : L("切换上方的分组查看其他检查结果")))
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
                    if let size = update.downloadSize {
                        Text(Format.bytes(size))
                            .font(.numeric(9.5))
                            .foregroundStyle(Theme.textFaint)
                    }
                    if let note = update.note {
                        Text(note)
                            .font(.system(size: 9.5))
                            .foregroundStyle(Theme.textFaint)
                            .lineLimit(1)
                    }
                    if model.isIgnored(update) {
                        Tag(text: L("已忽略"), color: Theme.textFaint)
                    }
                }
                if let notes = update.releaseNotes, !notes.isEmpty {
                    Text(notes)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textDim)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 8)

            trailing(update)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6.5)
        .contentShape(Rectangle())
        .contextMenu {
            if let notes = update.releaseNotes, !notes.isEmpty {
                Button(L("查看更新说明")) { notesUpdate = update }
            }
            if model.isIgnored(update) {
                Button(L("取消忽略此版本")) { model.unignore(update) }
            } else if update.isAvailable {
                Button(L("忽略此版本")) { model.ignore(update) }
            }
        }
    }

    @ViewBuilder
    private func trailing(_ update: AppUpdate) -> some View {
        switch update.status {
        case .available:
            if model.isIgnored(update) {
                Button(L("取消忽略")) { model.unignore(update) }
                    .buttonStyle(GhostButtonStyle(compact: true))
            } else if let progress = model.storeProgress[update.id] {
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

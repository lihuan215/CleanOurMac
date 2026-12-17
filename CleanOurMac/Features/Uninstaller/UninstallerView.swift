import SwiftUI
import AppKit

@MainActor
final class UninstallerModel: ObservableObject {
    enum SortMode: String, CaseIterable, Identifiable {
        case name, size, installed

        var id: String { rawValue }

        var title: String {
            switch self {
            case .name: return L("按名称")
            case .size: return L("按体积")
            case .installed: return L("按安装时间")
            }
        }
    }

    @Published var apps: [InstalledApp] = []
    @Published var loading = true
    @Published var sizingProgress: Double = 0
    @Published var query = ""
    @Published var sort: SortMode = .name
    @Published var unusedOnly = false
    @Published var batchMode = false
    @Published var batchSelection: Set<String> = []
    @Published var batchWorking = false
    @Published var batchSummary: String?
    /// 批量卸载中移到废纸篓的体积，用于提示清空废纸篓
    @Published var batchTrashedBytes: Int64 = 0
    @Published var selectedID: String?
    @Published var leftovers: [ScanEntry] = []
    @Published var selectedLeftovers: Set<String> = []
    /// 与其它已安装应用共用的组容器，默认不勾选
    @Published var sharedLeftoverIDs: Set<String> = []
    /// 该应用关联的系统登录项
    @Published var loginItems: [AppLoginItem] = []
    @Published var selectedLoginItems: Set<String> = []
    @Published var loadingLeftovers = false
    @Published var report: CleanReport?
    @Published var working = false
    @Published var confirmTarget: InstalledApp?
    /// 废纸篓里发现的应用残留（应用本体已被用户删除）
    @Published var trashed: UninstallRequest?
    /// 已卸载应用残留扫描
    @Published var orphanMode = false
    @Published var orphanScanning = false
    @Published var orphanScanned = false
    @Published var orphans: [OrphanResidue] = []
    @Published var selectedOrphans: Set<String> = []
    @Published var orphanIncomplete = false
    private var orphanToken: ScanToken?

    /// 超过该天数未使用的应用会在「未使用」筛选中展示
    static let unusedCutoffDays = 90

    var filtered: [InstalledApp] {
        var base = apps
        if unusedOnly {
            base = base.filter { isUnused($0) }
        }
        if !query.isEmpty {
            base = base.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                || $0.bundleID.localizedCaseInsensitiveContains(query)
            }
        }
        switch sort {
        case .name:
            return base.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size:
            return base.sorted { $0.size > $1.size }
        case .installed:
            return base.sorted {
                ($0.installed ?? $0.modified ?? .distantPast) > ($1.installed ?? $1.modified ?? .distantPast)
            }
        }
    }

    /// 最近活动时间：优先 Spotlight 的最近使用时间，退回安装/修改时间
    func activityDate(of app: InstalledApp) -> Date? {
        app.lastUsed ?? app.installed ?? app.modified
    }

    func isUnused(_ app: InstalledApp) -> Bool {
        guard let date = activityDate(of: app) else { return false }
        let cutoff = Date().addingTimeInterval(-Double(Self.unusedCutoffDays) * 24 * 3600)
        return date < cutoff
    }

    func toggleBatch(_ app: InstalledApp) {
        if batchSelection.contains(app.id) {
            batchSelection.remove(app.id)
        } else {
            batchSelection.insert(app.id)
        }
    }

    func setBatchMode(_ enabled: Bool) {
        batchMode = enabled
        batchSelection = []
    }

    func selectAllVisibleForBatch() {
        batchSelection.formUnion(filtered.map(\.id))
    }

    func clearBatchSelection() {
        batchSelection = []
    }

    /// 批量卸载：仅移除应用本体（不自动勾选残留），残留可之后用残留扫描清理
    func uninstallBatch() async {
        guard !batchWorking, !working else { return }
        let targets = apps.filter { batchSelection.contains($0.id) }
        guard !targets.isEmpty else { return }
        batchWorking = true
        defer { batchWorking = false }
        batchTrashedBytes = 0

        var totalFreed: Int64 = 0
        var trashedBytes: Int64 = 0
        var removedCount = 0
        var failures = 0
        var restoreMap: [String: String] = [:]
        var removedAppIDs = Set<String>()
        var removedNames: [String] = []

        for app in targets {
            let report = await Cleaner.uninstall(app: app, leftovers: [], selectedLoginItemNames: nil)
            if report.preview {
                batchSummary = L("试运行：不会实际卸载应用")
                return
            }
            totalFreed += report.freed
            trashedBytes += report.trashedBytes
            removedCount += report.removedCount
            failures += report.failures.count
            for (key, value) in report.trashMap {
                restoreMap[key] = value
            }
            if report.removed.contains(app.url.path) {
                removedAppIDs.insert(app.id)
                removedNames.append(app.name)
            }
        }

        guard !removedAppIDs.isEmpty else {
            batchSummary = L("未能卸载所选应用")
            return
        }
        apps.removeAll { removedAppIDs.contains($0.id) }
        batchSelection.subtract(removedAppIDs)
        if selectedID.map({ removedAppIDs.contains($0) }) == true {
            selectedID = nil
            leftovers = []
            loginItems = []
            selectedLeftovers = []
            selectedLoginItems = []
        }
        HistoryStore.shared.append(ActivityRecord(
            kind: .uninstall,
            title: L("批量卸载 {0} 个应用", [String(describing: (removedAppIDs.count))]),
            detail: L("已卸载：{0}；失败 {1} 项", [String(describing: (removedNames.joined(separator: L("、")))), String(describing: (failures))]),
            freed: totalFreed,
            itemCount: removedCount,
            restoreMap: restoreMap.isEmpty ? nil : restoreMap
        ))
        batchTrashedBytes = trashedBytes
        batchSummary = trashedBytes > 0
            ? L("已卸载 {0} 个应用，约 {1} 已移到废纸篓", [
                String(describing: (removedAppIDs.count)),
                String(describing: (Format.bytes(trashedBytes)))
            ])
            : L("已卸载 {0} 个应用，释放 {1}", [
                String(describing: (removedAppIDs.count)),
                String(describing: (Format.bytes(totalFreed)))
            ])
    }

    var selectedApp: InstalledApp? {
        apps.first { $0.id == selectedID }
    }

    /// 同名应用（如独立应用与浏览器生成的网页应用）
    var duplicateAppNames: Set<String> {
        var counts: [String: Int] = [:]
        for app in apps {
            counts[app.name.lowercased(), default: 0] += 1
        }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    var leftoverSize: Int64 {
        leftovers.filter { selectedLeftovers.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    /// 普通残留文件（不含 LaunchAgents / LaunchDaemons 启动项）
    var regularLeftovers: [ScanEntry] {
        leftovers.filter { !Self.isStartupEntry($0) }
    }

    /// LaunchAgents / LaunchDaemons / PrivilegedHelperTools 启动项
    var startupPlists: [ScanEntry] {
        leftovers.filter { Self.isStartupEntry($0) }
    }

    var regularLeftoverSize: Int64 {
        regularLeftovers.reduce(0) { $0 + $1.size }
    }

    var startupItemCount: Int {
        startupPlists.count + loginItems.count
    }

    var startupSize: Int64 {
        startupPlists.reduce(0) { $0 + $1.size }
    }

    private static func isStartupEntry(_ entry: ScanEntry) -> Bool {
        let path = entry.url.path
        return path.contains("/LaunchAgents/")
            || path.contains("/LaunchDaemons/")
            || path.contains("/PrivilegedHelperTools/")
    }

    var orphanSize: Int64 {
        orphans.reduce(0) { $0 + $1.size }
    }

    var selectedOrphanSize: Int64 {
        orphans.filter { selectedOrphans.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    /// 已选中的「按名称推测」残留数量，清理前需要额外确认
    var selectedNameInferredCount: Int {
        orphans.filter { selectedOrphans.contains($0.id) && $0.nameInferred }.count
    }

    var hasNameInferredOrphans: Bool {
        orphans.contains { $0.nameInferred }
    }

    var orphanUserGroups: [OrphanGroup] {
        OrphanScanner.group(orphans.filter { !$0.requiresAdmin })
    }

    var orphanAdminGroups: [OrphanGroup] {
        OrphanScanner.group(orphans.filter { $0.requiresAdmin })
    }

    // MARK: - 加载

    func load() async {
        guard apps.isEmpty else { return }
        loading = true
        let list = await Task.detached(priority: .userInitiated) { AppScanner.installedApps() }.value
        apps = list
        loading = false
        await measureSizes()
    }

    private func measureSizes() async {
        let targets = apps
        guard !targets.isEmpty else { return }
        var done = 0
        await withTaskGroup(of: (String, Int64).self) { group in
            var iterator = targets.makeIterator()
            for _ in 0..<min(6, targets.count) {
                guard let app = iterator.next() else { break }
                group.addTask {
                    let size = await Task.detached(priority: .utility) { AppScanner.size(of: app.url) }.value
                    return (app.id, size)
                }
            }
            while let (id, size) = await group.next() {
                done += 1
                if let idx = apps.firstIndex(where: { $0.id == id }) {
                    apps[idx].size = size
                }
                sizingProgress = Double(done) / Double(targets.count)
                if let app = iterator.next() {
                    group.addTask {
                        let size = await Task.detached(priority: .utility) { AppScanner.size(of: app.url) }.value
                        return (app.id, size)
                    }
                }
            }
        }
        sizingProgress = 1
    }

    // MARK: - 选择应用

    func select(_ app: InstalledApp?) async {
        orphanMode = false
        selectedID = app?.id
        report = nil
        leftovers = []
        selectedLeftovers = []
        sharedLeftoverIDs = []
        loginItems = []
        selectedLoginItems = []
        guard let app else { return }
        loadingLeftovers = true
        let found = await Task.detached(priority: .userInitiated) { AppScanner.leftovers(for: app) }.value
        let shared = await Task.detached(priority: .utility) {
            AppScanner.sharedLeftoverIDs(for: app, leftovers: found)
        }.value
        let login = await LoginItems.matchingAppLoginItems(appName: app.name, bundleID: app.bundleID, appURL: app.url)
        leftovers = found
        sharedLeftoverIDs = shared
        // 共用容器默认不勾选，避免误删其它应用也在使用的数据
        selectedLeftovers = Set(found.map { $0.id }).subtracting(shared)
        loginItems = login
        selectedLoginItems = Set(login.map(\.id))
        loadingLeftovers = false
    }

    func toggleLeftover(_ entry: ScanEntry) {
        if selectedLeftovers.contains(entry.id) {
            selectedLeftovers.remove(entry.id)
        } else {
            selectedLeftovers.insert(entry.id)
        }
    }

    func toggleLoginItem(_ item: AppLoginItem) {
        if selectedLoginItems.contains(item.id) {
            selectedLoginItems.remove(item.id)
        } else {
            selectedLoginItems.insert(item.id)
        }
    }

    // MARK: - 废纸篓发现的残留

    func applyTrashed(_ request: UninstallRequest) {
        orphanMode = false
        trashed = request
        selectedID = nil
        report = nil
        leftovers = request.leftovers
        loginItems = []
        selectedLoginItems = []
        let shared: Set<String>
        if let app = AppScanner.readApp(request.appURL) {
            shared = AppScanner.sharedLeftoverIDs(for: app, leftovers: request.leftovers)
        } else {
            shared = []
        }
        sharedLeftoverIDs = shared
        selectedLeftovers = Set(request.leftovers.map { $0.id }).subtracting(shared)
        Task {
            let items = await LoginItems.matchingAppLoginItems(
                appName: request.appName, bundleID: request.bundleID, appURL: request.appURL
            )
            guard trashed?.id == request.id else { return }
            loginItems = items
            selectedLoginItems = Set(items.map(\.id))
        }
    }

    func dismissTrashed() {
        trashed = nil
        leftovers = []
        selectedLeftovers = []
        sharedLeftoverIDs = []
        loginItems = []
        selectedLoginItems = []
    }

    func cleanTrashedLeftovers() async {
        guard let request = trashed, !working else { return }
        let chosen = leftovers.filter { selectedLeftovers.contains($0.id) }
        guard !chosen.isEmpty else { return }

        working = true
        let chosenLoginNames = Set(loginItems.filter { selectedLoginItems.contains($0.id) }.map(\.name))
        // 试运行模式下不改动登录项与后台服务
        if !Preferences.shared.previewOnly {
            await LoginItems.cleanupForUninstall(
                appName: request.appName, bundleID: request.bundleID, appURL: request.appURL,
                selectedLoginItemNames: loginItems.isEmpty ? nil : chosenLoginNames
            )
        }
        let report = await Cleaner.trash(chosen)
        self.report = report
        working = false
        guard !report.preview else { return }

        HistoryStore.shared.append(ActivityRecord(
            kind: .uninstall,
            title: L("清理 {0} 残留", [String(describing: (request.appName))]),
            detail: L("移除 {0} 项残留，失败 {1} 项", [String(describing: (report.removedCount)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removedCount,
            restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
        ))

        let removed = Set(report.removed)
        if report.failures.isEmpty {
            trashed = nil
            leftovers = []
            selectedLeftovers = []
            loginItems = []
            selectedLoginItems = []
        } else {
            leftovers = chosen.filter { !removed.contains($0.path) }
            selectedLeftovers = Set(leftovers.map { $0.id })
        }
    }

    // MARK: - 已卸载残留

    func scanOrphans() async {
        guard !orphanScanning else { return }
        orphanMode = true
        selectedID = nil
        trashed = nil
        report = nil
        leftovers = []
        selectedLeftovers = []
        loginItems = []
        selectedLoginItems = []
        loadingLeftovers = false
        orphanScanning = true
        orphanScanned = false
        orphanIncomplete = false
        let token = ScanToken()
        orphanToken = token

        let found = await Task.detached(priority: .userInitiated) {
            OrphanScanner.scan(token: token)
        }.value
        orphans = found
        selectedOrphans = []
        orphanScanning = false
        orphanScanned = true
        orphanIncomplete = token.isCancelled
        orphanToken = nil
    }

    func cancelOrphanScan() {
        orphanToken?.cancel()
    }

    func toggleOrphan(_ residue: OrphanResidue) {
        if selectedOrphans.contains(residue.id) {
            selectedOrphans.remove(residue.id)
        } else {
            selectedOrphans.insert(residue.id)
        }
    }

    func toggleOrphanGroup(_ group: OrphanGroup) {
        let ids = group.residues.map(\.id)
        if ids.allSatisfy({ selectedOrphans.contains($0) }) {
            selectedOrphans.subtract(ids)
        } else {
            selectedOrphans.formUnion(ids)
        }
    }

    func selectAllOrphans() {
        selectedOrphans = Set(orphans.map(\.id))
    }

    func clearOrphanSelection() {
        selectedOrphans = []
    }

    func cleanOrphans() async {
        guard !working else { return }
        let chosen = orphans.filter { selectedOrphans.contains($0.id) }
        guard !chosen.isEmpty else { return }

        working = true
        let report = await Cleaner.trash(chosen.map(\.entry))
        self.report = report
        working = false
        guard !report.preview else { return }

        guard !report.removed.isEmpty else { return }
        HistoryStore.shared.append(ActivityRecord(
            kind: .uninstall,
            title: L("清理已卸载应用残留"),
            detail: L("移除 {0} 项残留，失败 {1} 项", [String(describing: (report.removed.count)), String(describing: (report.failures.count))]),
            freed: report.freed,
            itemCount: report.removed.count,
            restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
        ))
        let removed = Set(report.removed)
        orphans.removeAll { removed.contains($0.url.path) }
        selectedOrphans = selectedOrphans.intersection(Set(orphans.map(\.id)))
    }

    // MARK: - 卸载

    func uninstall(_ app: InstalledApp) async {
        guard !working else { return }
        working = true
        let chosen = leftovers.filter { selectedLeftovers.contains($0.id) }
        let chosenLoginNames = Set(loginItems.filter { selectedLoginItems.contains($0.id) }.map(\.name))
        let report = await Cleaner.uninstall(
            app: app,
            leftovers: chosen,
            selectedLoginItemNames: loginItems.isEmpty ? nil : chosenLoginNames
        )
        self.report = report
        working = false
        guard !report.preview else { return }

        let removedApp = report.removed.contains(app.url.path)

        if removedApp {
            HistoryStore.shared.append(ActivityRecord(
                kind: .uninstall,
                title: L("卸载 {0}", [String(describing: (app.name))]),
                detail: L("移除应用与 {0} 个残留项，失败 {1} 项", [String(describing: (chosen.count)), String(describing: (report.failures.count))]),
                freed: report.freed,
                itemCount: report.removed.count,
                restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
            ))
            apps.removeAll { $0.id == app.id }
            selectedID = nil
            leftovers = []
            selectedLeftovers = []
            loginItems = []
            selectedLoginItems = []
        } else if !report.removed.isEmpty {
            // 应用本体没移除（通常是取消了管理员授权），保留应用并只清掉已处理的残留
            HistoryStore.shared.append(ActivityRecord(
                kind: .uninstall,
                title: L("清理 {0} 部分残留", [String(describing: (app.name))]),
                detail: L("移除 {0} 项，失败 {1} 项", [String(describing: (report.removed.count)), String(describing: (report.failures.count))]),
                freed: report.freed,
                itemCount: report.removed.count,
                restoreMap: report.trashMap.isEmpty ? nil : report.trashMap
            ))
            leftovers = chosen.filter { !report.removed.contains($0.path) }
            selectedLeftovers = Set(leftovers.map { $0.id })
        } else {
            leftovers = chosen.filter { !report.removed.contains($0.path) }
            selectedLeftovers = Set(leftovers.map { $0.id })
        }
    }
}

// MARK: - 视图

struct UninstallerView: View {
    @StateObject private var model = UninstallerModel()
    @EnvironmentObject private var state: AppState
    @ObservedObject private var prefs = Preferences.shared
    @State private var fdaGranted = true
    @State private var confirmOrphanCleanup = false
    @State private var confirmBatchUninstall = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            HStack(spacing: 0) {
                appList
                Divider().overlay(Theme.stroke)
                detailPane
            }
        }
        .task {
            fdaGranted = FullDiskAccess.probe() == .granted
            // 首次进入该页时消费拖入废纸篓触发的残留请求（onChange 不会对初始值触发）
            if let request = state.uninstallRequest {
                state.uninstallRequest = nil
                model.applyTrashed(request)
            }
            await model.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            let now = FullDiskAccess.probe() == .granted
            guard now != fdaGranted else { return }
            fdaGranted = now
            // 授权后重新扫描当前选中的应用，补齐容器与共享容器残留
            if now, let app = model.selectedApp {
                Task { await model.select(app) }
            }
        }
        .onChange(of: state.uninstallRequest?.id) { _, _ in
            guard let request = state.uninstallRequest else { return }
            model.applyTrashed(request)
            state.uninstallRequest = nil
        }
        .alert(item: $model.confirmTarget) { app in
            Alert(
                title: Text(L("卸载 {0}？", [String(describing: (app.name))])),
                message: Text(L("应用本体与勾选的残留项会移到废纸篓；需要管理员权限的系统级残留会被永久删除（{0}）。", [String(describing: (Format.bytes(app.size + model.leftoverSize)))])),
                primaryButton: .destructive(Text(L("卸载"))) {
                    runUninstall(app)
                },
                secondaryButton: .cancel(Text(L("取消")))
            )
        }
        .alert(L("清理选中的残留？"), isPresented: $confirmOrphanCleanup) {
            Button(L("取消"), role: .cancel) {}
            Button(L("清理"), role: .destructive) { runOrphanClean() }
        } message: {
            Text(L("将清理 {0} 项残留，其中 {1} 项为「按名称推测」，可能误删其他应用的数据。请确认后再继续。",
                   [String(describing: (model.selectedOrphans.count)),
                    String(describing: (model.selectedNameInferredCount))]))
        }
        .alert(L("批量卸载选中的应用？"), isPresented: $confirmBatchUninstall) {
            Button(L("取消"), role: .cancel) {}
            Button(L("卸载"), role: .destructive) {
                Task {
                    await model.uninstallBatch()
                    state.refreshDisk()
                    state.refreshTrash()
                    if let summary = model.batchSummary {
                        state.showToast(summary, offerEmptyTrash: model.batchTrashedBytes > 0)
                    }
                }
            }
        } message: {
            Text(L("将卸载选中的 {0} 个应用本体，不会自动删除残留文件；残留可在之后用「扫描已卸载残留」清理。",
                   [String(describing: (model.batchSelection.count))]))
        }
    }

    private func runOrphanClean() {
        Task {
            await model.cleanOrphans()
            state.refreshDisk()
            state.refreshTrash()
            if let report = model.report {
                state.showToast(report.freedSummary, offerEmptyTrash: report.trashedBytes > 0)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("应用卸载"))
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("移除应用本体，同时清理缓存、偏好与容器残留"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
            if !state.trash.isEmpty || !state.trash.accessible {
                Button {
                    state.requestEmptyTrash()
                } label: {
                    Label(L("清空废纸篓"), systemImage: "trash")
                }
                .buttonStyle(GhostButtonStyle(compact: true))
                .help(state.trash.accessible ? L("永久删除废纸篓中的 {0} 项（约 {1}）", [
                    String(describing: (state.trash.count)),
                    String(describing: (Format.bytes(state.trash.size)))
                ]) : L("清空废纸篓需要完全磁盘访问权限"))
            }
            if model.loading || model.sizingProgress < 1 {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.loading ? L("正在读取应用…") : L("正在统计体积…"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textFaint)
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }

    private func runUninstall(_ app: InstalledApp) {
        Task {
            await model.uninstall(app)
            state.refreshDisk()
            state.refreshTrash()
            if let report = model.report {
                if report.preview {
                    state.showToast(report.freedSummary)
                } else if report.removed.contains(app.url.path) {
                    if report.trashedBytes > 0 {
                        state.showToast(L("已卸载 {0}，约 {1} 已移到废纸篓", [
                            String(describing: (app.name)),
                            String(describing: (Format.bytes(report.trashedBytes)))
                        ]), offerEmptyTrash: true)
                    } else {
                        state.showToast(L("已卸载 {0}，释放 {1}", [String(describing: (app.name)), String(describing: (Format.bytes(report.freed)))]))
                    }
                } else if !report.removed.isEmpty {
                    state.showToast(L("已清理部分残留，应用本体未移除"), offerEmptyTrash: report.trashedBytes > 0)
                } else if !report.failures.isEmpty {
                    state.showToast(L("未能卸载 {0}", [String(describing: (app.name))]))
                }
            }
        }
    }

    private var appList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
                TextField(L("搜索应用"), text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface(0.06)))
            .padding(12)

            HStack(spacing: 4) {
                ForEach(UninstallerModel.SortMode.allCases) { mode in
                    Button {
                        model.sort = mode
                    } label: {
                        Text(mode.title)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(model.sort == mode ? .white : Theme.textDim)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(model.sort == mode
                                               ? AnyShapeStyle(Theme.accentGradient)
                                               : AnyShapeStyle(Theme.surface(0.05)))
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            HStack(spacing: 8) {
                Toggle(L("仅看 {0} 天未使用", [String(describing: (UninstallerModel.unusedCutoffDays))]), isOn: $model.unusedOnly)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textDim)
                Spacer(minLength: 0)
                Button(model.batchMode ? L("退出批量") : L("批量选择")) {
                    model.setBatchMode(!model.batchMode)
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Button {
                if model.orphanScanning {
                    model.cancelOrphanScan()
                } else {
                    Task { await model.scanOrphans() }
                }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.14)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("扫描已卸载残留"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text(model.orphanScanning ? L("点击停止扫描") : L("应用已删除但数据还在"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(Theme.textFaint)
                    }
                    Spacer(minLength: 4)
                    if model.orphanScanning {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(model.orphanMode ? Theme.accent.opacity(0.14) : Theme.surface(0.04))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.bottom, 6)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.filtered) { app in
                        AppRow(app: app,
                               isSelected: model.selectedID == app.id,
                               showPath: model.duplicateAppNames.contains(app.name.lowercased()),
                               batchMode: model.batchMode,
                               batchSelected: model.batchSelection.contains(app.id)) {
                            if model.batchMode {
                                model.toggleBatch(app)
                            } else {
                                Task { await model.select(app) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }

            if model.batchMode {
                HStack(spacing: 8) {
                    Text(L("已选 {0} 个", [String(describing: (model.batchSelection.count))]))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textFaint)
                    Spacer(minLength: 0)
                    Button(L("全选")) { model.selectAllVisibleForBatch() }
                        .buttonStyle(GhostButtonStyle(compact: true))
                    Button(L("卸载所选")) { confirmBatchUninstall = true }
                        .buttonStyle(PrimaryButtonStyle(compact: true))
                        .disabled(model.batchSelection.isEmpty || model.batchWorking)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
            }
        }
        .frame(width: 330)
    }

    @ViewBuilder
    private var detailPane: some View {
        if model.orphanMode {
            orphanPane
        } else if let app = model.selectedApp {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 14) {
                        AppIcon(url: app.url, size: 54)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.name)
                                .font(.display(17, weight: .bold))
                                .foregroundStyle(Theme.text)
                            Text(app.bundleID)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.textFaint)
                        }
                        Spacer(minLength: 0)
                    }
                    FlowLayout(spacing: 6) {
                        Tag(text: "v\(app.version)", color: Theme.secondary)
                        Tag(text: Format.bytes(app.size), color: Theme.accent)
                        Tag(text: L("安装于 {0}", [String(describing: (Format.date(app.installed ?? app.modified)))]), color: Theme.textFaint)
                        if let lastUsed = app.lastUsed {
                            Tag(text: L("最近使用 {0}", [String(describing: (Format.date(lastUsed)))]), color: Theme.textFaint)
                        }
                        if model.isUnused(app) {
                            Tag(text: L("{0} 天未使用", [String(describing: (UninstallerModel.unusedCutoffDays))]), color: Theme.warn)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 20)
                .padding(.bottom, 16)

                if !fdaGranted {
                    fdaWarning
                }

                if model.leftovers.isEmpty && model.loginItems.isEmpty && !model.loadingLeftovers {
                    EmptyHint(symbol: "sparkle", title: L("没有发现残留文件"), detail: L("这个应用很干净"))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            residualSectionHeader()

                            if model.regularLeftovers.isEmpty {
                                if !model.loadingLeftovers {
                                    Text(L("没有发现残留文件"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.textFaint)
                                        .padding(.horizontal, 22)
                                        .padding(.vertical, 6)
                                }
                            } else {
                                ForEach(model.regularLeftovers) { entry in
                                    leftoverRow(entry)
                                }
                            }

                            if model.startupItemCount > 0 {
                                startupSectionHeader

                                ForEach(model.startupPlists) { entry in
                                    leftoverRow(entry)
                                }
                                ForEach(model.loginItems) { item in
                                    loginItemRow(item)
                                }
                            }
                        }
                        .padding(.bottom, 10)
                    }
                }

                Spacer(minLength: 0)

                HStack(spacing: 12) {
                    Text(L("将释放 {0}", [String(describing: (Format.bytes(app.size + model.leftoverSize)))]))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textDim)
                    Spacer()
                    Button {
                        if prefs.confirmBeforeClean {
                            model.confirmTarget = app
                        } else {
                            runUninstall(app)
                        }
                    } label: {
                        Label(model.working ? L("正在卸载…") : L("卸载应用"), systemImage: "trash.slash")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(model.working)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
            }
        } else if let trashed = model.trashed {
            trashedPane(trashed)
        } else {
            EmptyHint(symbol: "hand.point.up.left", title: L("选择一个应用"), detail: L("查看可清理的残留文件"))
        }
    }

    private var fdaWarning: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 11))
            Text(L("未获得完全磁盘访问权限，应用的沙盒容器与共享容器残留可能无法被扫描出来"))
                .font(.system(size: 10.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(L("去授权")) { FullDiskAccess.openSettings() }
                .buttonStyle(GhostButtonStyle(compact: true))
        }
        .foregroundStyle(Theme.warn)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.warn.opacity(0.10)))
        .padding(.horizontal, 22)
        .padding(.bottom, 10)
    }

    /// 残留文件分区标题（与启动项一起放在同一个 ScrollView 内）
    private func residualSectionHeader(topPadding: CGFloat = 0) -> some View {
        HStack(alignment: .bottom) {
            SectionTitle(title: L("残留文件"), subtitle: L("勾选后与应用一起移除"))
            Spacer()
            if model.loadingLeftovers {
                ProgressView().controlSize(.small)
            } else {
                Text(L("{0} 项 · {1}", [String(describing: (model.regularLeftovers.count)), String(describing: (Format.bytes(model.regularLeftoverSize)))]))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, topPadding)
        .padding(.bottom, 10)
    }

    /// 启动项分区标题：与残留文件标题保持同样的左右对齐和统计
    private var startupSectionHeader: some View {
        HStack(alignment: .bottom) {
            SectionTitle(title: L("启动项"), subtitle: L("勾选后与应用一起移除"))
            Spacer()
            Text(model.startupSize > 0
                 ? L("{0} 项 · {1}", [String(describing: (model.startupItemCount)), String(describing: (Format.bytes(model.startupSize)))])
                 : L("{0} 项", [String(describing: (model.startupItemCount))]))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textFaint)
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private func leftoverRow(_ entry: ScanEntry) -> some View {
        HStack(spacing: 10) {
            Button {
                model.toggleLeftover(entry)
            } label: {
                Image(systemName: model.selectedLeftovers.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(model.selectedLeftovers.contains(entry.id) ? Theme.accent : Theme.textFaint)
            }
            .buttonStyle(.plain)

            Text(entry.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
                .truncationMode(.middle)
            if model.sharedLeftoverIDs.contains(entry.id) {
                Tag(text: L("其他应用共用"), color: Theme.warn)
            }

            Spacer()

            Text(Format.bytes(entry.size))
                .font(.numeric(10.5))
                .foregroundStyle(Theme.textFaint)

            Button {
                state.reveal(entry.url)
            } label: {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("在访达中显示"))
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 5)
    }

    private func loginItemRow(_ item: AppLoginItem) -> some View {
        HStack(spacing: 10) {
            Button {
                model.toggleLoginItem(item)
            } label: {
                Image(systemName: model.selectedLoginItems.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(model.selectedLoginItems.contains(item.id) ? Theme.accent : Theme.textFaint)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textDim)
                    .lineLimit(1)
                if let path = item.path, !path.isEmpty {
                    Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 5)
    }

    /// 已卸载应用残留列表
    private var orphanPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                IconBadge(symbol: "sparkles", gradient: Theme.warmGradient, size: 54)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("已卸载应用残留"))
                        .font(.display(17, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(L("这些数据找不到对应的已安装应用，确认后再清理"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textFaint)
                    HStack(spacing: 6) {
                        Tag(text: L("{0} 项 · {1}", [String(describing: (model.orphans.count)), String(describing: (Format.bytes(model.orphanSize)))]),
                            color: Theme.accent)
                    }
                }
                Spacer()
                if !model.orphans.isEmpty && !model.orphanScanning {
                    Button(model.selectedOrphans.count == model.orphans.count ? L("取消全选") : L("全选当前列表")) {
                        if model.selectedOrphans.count == model.orphans.count {
                            model.clearOrphanSelection()
                        } else {
                            model.selectAllOrphans()
                        }
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                }
                Button(L("重新扫描")) {
                    Task { await model.scanOrphans() }
                }
                .buttonStyle(GhostButtonStyle(compact: true))
                .disabled(model.orphanScanning)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 16)

            Divider().overlay(Theme.stroke)

            if model.orphanIncomplete {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.warn)
                    Text(L("扫描已停止或超时，结果可能不完整"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textDim)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.warn.opacity(0.10)))
                .padding(.horizontal, 22)
                .padding(.top, 10)
            }

            if model.hasNameInferredOrphans {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.warn)
                        .padding(.top, 1)
                    Text(L("标记为「按名称推测」的残留可能属于其他应用或命令行工具，清理前请仔细核对其路径。"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.warn.opacity(0.10)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.warn.opacity(0.25), lineWidth: 1))
                .padding(.horizontal, 22)
                .padding(.top, 10)
            }

            if model.orphanScanning {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(L("正在扫描残留…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textFaint)
                    Button(L("停止扫描")) { model.cancelOrphanScan() }
                        .buttonStyle(GhostButtonStyle(compact: true))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.orphans.isEmpty {
                EmptyHint(symbol: "sparkle", title: L("没有发现已卸载残留"), detail: L("所有数据目录都能对应到已安装的应用"))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        orphanGroupList(model.orphanUserGroups)
                        if !model.orphanAdminGroups.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.shield")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.warn)
                                Text(L("需要管理员权限"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.warn)
                            }
                            .padding(.horizontal, 22)
                            .padding(.top, 10)
                            .padding(.bottom, 4)
                            orphanGroupList(model.orphanAdminGroups)
                        }
                    }
                    .padding(.vertical, 10)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                Text(L("将释放 {0}", [String(describing: (Format.bytes(model.selectedOrphanSize)))]))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                Spacer()
                Button {
                    if model.selectedNameInferredCount > 0 {
                        confirmOrphanCleanup = true
                    } else {
                        runOrphanClean()
                    }
                } label: {
                    Label(model.working ? L("正在清理…") : L("清理选中的残留"), systemImage: "trash")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.working || model.selectedOrphans.isEmpty)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
        }
    }

    @ViewBuilder
    private func orphanGroupList(_ groups: [OrphanGroup]) -> some View {
        ForEach(groups) { group in
            let allSelected = group.residues.allSatisfy { model.selectedOrphans.contains($0.id) }
            let anySelected = group.residues.contains { model.selectedOrphans.contains($0.id) }
            HStack(spacing: 8) {
                Button {
                    model.toggleOrphanGroup(group)
                } label: {
                    Image(systemName: allSelected ? "checkmark.circle.fill" : (anySelected ? "minus.circle" : "circle"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(allSelected ? Theme.accent
                                         : (anySelected ? Theme.accent.opacity(0.8) : Theme.textFaint))
                }
                .buttonStyle(.plain)

                Text(group.displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if group.displayName.lowercased() != group.key.lowercased() {
                    Text(group.key)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(L("{0} 项", [String(describing: (group.residues.count))]))
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textFaint)
                Spacer()
                Text(Format.bytes(group.totalSize))
                    .font(.numeric(10.5, weight: .semibold))
                    .foregroundStyle(Theme.textDim)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 5)

            ForEach(group.residues) { residue in
                HStack(spacing: 10) {
                    Button {
                        model.toggleOrphan(residue)
                    } label: {
                        Image(systemName: model.selectedOrphans.contains(residue.id) ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 13))
                            .foregroundStyle(model.selectedOrphans.contains(residue.id) ? Theme.accent : Theme.textFaint)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 14)

                    HStack(spacing: 6) {
                        Text(residue.displayPath)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textDim)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        orphanReasonTag(residue.reason)
                    }

                    Spacer()

                    Text(Format.bytes(residue.size))
                        .font(.numeric(10.5))
                        .foregroundStyle(Theme.textFaint)

                    Button {
                        state.reveal(residue.url)
                    } label: {
                        Image(systemName: "arrow.up.forward.square")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textFaint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("在访达中显示"))
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private func orphanReasonTag(_ reason: OrphanResidue.Reason) -> some View {
        switch reason {
        case .nameOnly: Tag(text: L("按名称推测"), color: Theme.warn)
        case .service: Tag(text: L("服务残留"), color: Theme.warn)
        case .teamID, .bundleID: EmptyView()
        }
    }

    /// 应用已被拖进废纸篓：只剩残留可以清理
    private func trashedPane(_ request: UninstallRequest) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                AppIcon(url: request.appURL, size: 54)
                VStack(alignment: .leading, spacing: 3) {
                    Text(request.appName)
                        .font(.display(17, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(L("应用本体已在废纸篓，下面的残留可以一并清掉"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textFaint)
                    HStack(spacing: 6) {
                        Tag(text: request.bundleID, color: Theme.textFaint)
                        Tag(text: L("{0} 项 · {1}", [String(describing: (model.regularLeftovers.count)), String(describing: (Format.bytes(model.regularLeftoverSize)))]),
                            color: Theme.accent)
                    }
                }
                Spacer()
                Button(L("忽略")) { model.dismissTrashed() }
                    .buttonStyle(GhostButtonStyle(compact: true))
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 16)

            Divider().overlay(Theme.stroke)

            if !fdaGranted {
                fdaWarning
                    .padding(.top, 12)
            }

            if model.leftovers.isEmpty && model.loginItems.isEmpty {
                EmptyHint(symbol: "sparkle", title: L("没有发现残留文件"), detail: L("这个应用很干净"))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        residualSectionHeader(topPadding: 12)

                        if model.regularLeftovers.isEmpty {
                            Text(L("没有发现残留文件"))
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textFaint)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 6)
                        } else {
                            ForEach(model.regularLeftovers) { entry in
                                leftoverRow(entry)
                            }
                        }

                        if model.startupItemCount > 0 {
                            startupSectionHeader

                            ForEach(model.startupPlists) { entry in
                                leftoverRow(entry)
                            }
                            ForEach(model.loginItems) { item in
                                loginItemRow(item)
                            }
                        }
                    }
                    .padding(.bottom, 10)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                Text(L("将释放 {0}", [String(describing: (Format.bytes(model.leftoverSize)))]))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                Spacer()
                Button {
                    Task {
                        await model.cleanTrashedLeftovers()
                        state.refreshDisk()
                        state.refreshTrash()
                        if let report = model.report {
                            state.showToast(report.freedSummary, offerEmptyTrash: report.trashedBytes > 0)
                        }
                    }
                } label: {
                    Label(model.working ? L("正在清理…") : L("清理选中的残留"), systemImage: "trash")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.working || model.leftovers.isEmpty)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
        }
    }
}

private struct AppRow: View {
    let app: InstalledApp
    let isSelected: Bool
    var showPath: Bool = false
    var batchMode: Bool = false
    var batchSelected: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if batchMode {
                    Image(systemName: batchSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundStyle(batchSelected ? Theme.accent : Theme.textFaint)
                }
                AppIcon(url: app.url, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(app.isWebApp
                         ? L("v{0} · 网页应用", [String(describing: (app.version))])
                         : "v\(app.version)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                    if showPath {
                        Text(app.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.system(size: 8.5))
                            .foregroundStyle(Theme.textFaint.opacity(0.85))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 4)
                Text(app.size > 0 ? Format.bytes(app.size) : "…")
                    .font(.numeric(10.5))
                    .foregroundStyle(Theme.textFaint)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Theme.accent.opacity(0.14)
                          : (hovering ? Theme.surface(0.05) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// 带缓存的图标读取，避免列表滚动时反复解码
struct AppIcon: View {
    let url: URL
    var size: CGFloat = 32

    var body: some View {
        if let image = IconCache.shared.icon(for: url) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.24)
                .fill(Theme.surface(0.08))
                .frame(width: size, height: size)
        }
    }
}

final class IconCache {
    static let shared = IconCache()
    private let cache = NSCache<NSString, NSImage>()

    func icon(for url: URL) -> NSImage? {
        if let cached = cache.object(forKey: url.path as NSString) { return cached }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(image, forKey: url.path as NSString)
        return image
    }
}

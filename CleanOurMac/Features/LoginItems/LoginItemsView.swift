import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class LoginItemsModel: ObservableObject {
    enum Filter: String, CaseIterable, Identifiable {
        case all, broken, loginApps, agents, daemons

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return L("全部")
            case .broken: return L("失效")
            case .loginApps: return L("登录 App")
            case .agents: return L("启动代理")
            case .daemons: return L("启动守护")
            }
        }
    }

    @Published var items: [LoginItem] = []
    @Published var btmItems: [BackgroundTaskItem] = []
    @Published var btmLoading = false
    @Published var backups: [LoginItemBackup] = []
    @Published var filter: Filter = .all
    @Published var query = ""
    @Published var loading = true
    @Published var busy: Set<String> = []
    @Published var errorText: String?
    @Published var notice: String?

    var filtered: [LoginItem] {
        let base: [LoginItem]
        switch filter {
        case .all: base = items
        case .broken: base = items.filter { $0.isBroken }
        case .loginApps: base = items.filter { $0.kind == .loginApp }
        case .agents: base = items.filter { $0.kind == .launchAgent }
        case .daemons: base = items.filter { $0.kind == .launchDaemon }
        }
        guard !query.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(query)
            || ($0.appName ?? "").localizedCaseInsensitiveContains(query)
            || ($0.label ?? "").localizedCaseInsensitiveContains(query)
            || ($0.program ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    var sections: [(kind: LoginItem.Kind, items: [LoginItem])] {
        let order: [LoginItem.Kind] = [.loginApp, .launchAgent, .launchDaemon]
        return order.compactMap { kind in
            let matched = filtered.filter { $0.kind == kind }
            return matched.isEmpty ? nil : (kind, matched)
        }
    }

    var enabledCount: Int { items.filter { $0.enabled }.count }
    var brokenCount: Int { items.filter { $0.isBroken }.count }

    func count(for filter: Filter) -> Int {
        switch filter {
        case .all: return items.count
        case .broken: return brokenCount
        case .loginApps: return items.filter { $0.kind == .loginApp }.count
        case .agents: return items.filter { $0.kind == .launchAgent }.count
        case .daemons: return items.filter { $0.kind == .launchDaemon }.count
        }
    }

    func load() async {
        loading = true
        let snapshot = await LoginItems.load()
        items = snapshot.items
        errorText = snapshot.loginAppsError
        backups = LoginItemBackupStore.all()
        loading = false
    }

    /// 按需读取系统后台项：sfltool 内部会申请管理员权限，不能在页面加载时自动调用
    func loadBackgroundTasks() async {
        guard !btmLoading else { return }
        btmLoading = true
        btmItems = await LoginItems.backgroundTasks()
        btmLoading = false
    }

    func restoreBackup(_ record: LoginItemBackup) async {
        let result = await LoginItemBackupStore.restore(record)
        if result.ok {
            backups = LoginItemBackupStore.all()
            notice = L("已恢复 {0}", [String(describing: (URL(fileURLWithPath: record.originalPath).lastPathComponent))])
            await load()
        } else {
            errorText = result.message ?? L("恢复失败")
        }
    }

    func deleteBackup(_ record: LoginItemBackup) {
        LoginItemBackupStore.remove(record)
        backups = LoginItemBackupStore.all()
    }

    func setEnabled(_ item: LoginItem, enabled: Bool) async {
        guard !busy.contains(item.id) else { return }
        let previous = item.enabled
        if Preferences.shared.previewOnly {
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].enabled = previous
            }
            notice = L("试运行：不会实际修改登录项或后台服务")
            return
        }
        busy.insert(item.id)

        let result = await LoginItems.setEnabled(item, enabled: enabled)
        if result.ok {
            notice = result.message
            errorText = nil
        } else {
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].enabled = previous
            }
            errorText = result.message.isEmpty ? L("操作失败") : result.message
        }
        busy.remove(item.id)
    }

    /// 开关先行反馈，真正的系统调用在后台完成
    func applyOptimistic(_ item: LoginItem, enabled: Bool) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].enabled = enabled
    }

    func remove(_ item: LoginItem) async {
        guard !busy.contains(item.id) else { return }
        if Preferences.shared.previewOnly {
            notice = L("试运行：不会实际移除登录项或后台服务")
            return
        }
        busy.insert(item.id)

        let result: LoginItems.ActionResult
        if item.kind == .loginApp {
            result = await LoginItems.removeLoginApp(named: item.name)
        } else {
            result = await LoginItems.removePlist(item)
        }

        busy.remove(item.id)
        if result.ok {
            items.removeAll { $0.id == item.id }
            notice = result.message
            errorText = nil
            var restoreMap: [String: String]?
            if let original = item.path, let trashed = result.trashedPath {
                restoreMap = [original: trashed]
            }
            HistoryStore.shared.append(ActivityRecord(
                kind: .loginItem,
                title: L("移除登录项 {0}", [String(describing: (item.name))]),
                detail: item.kind == .loginApp ? L("从登录项中移除应用") : L("移除后台服务配置 {0}", [String(describing: (item.label ?? ""))]),
                freed: 0,
                itemCount: 1,
                restoreMap: restoreMap
            ))
            await load()
        } else {
            errorText = result.message.isEmpty ? L("操作失败") : result.message
        }
    }

    /// 批量移除所有失效登录项，写入活动记录与还原映射
    func removeBroken() async {
        let targets = items.filter { $0.isBroken && !busy.contains($0.id) }
        guard !targets.isEmpty else { return }
        if Preferences.shared.previewOnly {
            notice = L("试运行：不会实际移除失效登录项")
            return
        }
        for item in targets { busy.insert(item.id) }

        // 后台服务合并处理：系统级项目只弹一次管理员授权
        let plistItems = targets.filter { $0.kind != .loginApp }
        var results: [String: LoginItems.ActionResult] = [:]
        if !plistItems.isEmpty {
            results = await LoginItems.removePlistsBatch(plistItems)
        }

        var removed = 0
        var failed = 0
        var restoreMap: [String: String] = [:]
        for item in targets {
            let result: LoginItems.ActionResult
            if item.kind == .loginApp {
                result = await LoginItems.removeLoginApp(named: item.name)
            } else {
                result = results[item.id] ?? LoginItems.ActionResult(ok: false, message: L("操作失败"))
            }
            busy.remove(item.id)
            if result.ok {
                removed += 1
                if let original = item.path, let trashed = result.trashedPath {
                    restoreMap[original] = trashed
                }
            } else {
                failed += 1
            }
        }
        if removed > 0 {
            HistoryStore.shared.append(ActivityRecord(
                kind: .loginItem,
                title: L("清理失效登录项"),
                detail: L("移除 {0} 个失效登录项，失败 {1} 项",
                          [String(describing: (removed)), String(describing: (failed))]),
                freed: 0,
                itemCount: removed,
                restoreMap: restoreMap.isEmpty ? nil : restoreMap
            ))
        }
        await load()
        if removed > 0 && failed == 0 {
            notice = L("已移除 {0} 个失效登录项", [String(describing: (removed))])
            errorText = nil
        } else if removed > 0 {
            notice = L("已移除 {0} 个失效登录项，{1} 项失败",
                       [String(describing: (removed)), String(describing: (failed))])
        } else if failed > 0 {
            errorText = L("移除失效登录项失败")
        }
    }

    func addLoginApp(url: URL) async {
        if Preferences.shared.previewOnly {
            notice = L("试运行：不会实际添加登录项")
            return
        }
        let result = await LoginItems.addLoginApp(path: url.path)
        if result.ok {
            notice = result.message
            errorText = nil
            await load()
        } else {
            errorText = result.message.isEmpty ? L("添加失败") : result.message
        }
    }
}

struct LoginItemsView: View {
    private enum RemovalTarget: Identifiable {
        case single(LoginItem)
        case allBroken

        var id: String {
            switch self {
            case .single(let item): return item.id
            case .allBroken: return "all-broken"
            }
        }
    }

    @StateObject private var model = LoginItemsModel()
    @State private var pendingRemoval: RemovalTarget?
    @ObservedObject private var prefs = Preferences.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            content
        }
        .task {
            if model.items.isEmpty { await model.load() }
        }
        .alert(item: $pendingRemoval) { target in
            switch target {
            case .single(let item):
                return Alert(
                    title: Text(L("移除「{0}」？", [String(describing: (item.name))])),
                    message: Text(item.kind == .loginApp
                                 ? L("只是从登录项中移除，不会删除应用本体。")
                                 : L("会删除后台服务的配置文件并停止运行，需要时可由应用重新创建。")),
                    primaryButton: .destructive(Text(L("移除"))) {
                        Task { await model.remove(item) }
                    },
                    secondaryButton: .cancel(Text(L("取消")))
                )
            case .allBroken:
                return Alert(
                    title: Text(L("移除全部失效登录项？")),
                    message: Text(L("将移除所有指向的程序或宿主应用已不存在的登录项；用户级项目会移入废纸篓，系统级项目只需一次管理员授权，并在应用内保留备份。")),
                    primaryButton: .destructive(Text(L("移除"))) {
                        Task { await model.removeBroken() }
                    },
                    secondaryButton: .cancel(Text(L("取消")))
                )
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("登录项"))
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("管理开机自动启动的应用与后台服务，关闭不需要的项目可以加快登录"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()

            if model.loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("正在读取…"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textFaint)
                }
            }

            Button {
                addLoginApp()
            } label: {
                Label(L("添加登录项"), systemImage: "plus")
            }
            .buttonStyle(GhostButtonStyle(compact: true))

            Button {
                Task { await model.load() }
            } label: {
                Label(L("重新读取"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(GhostButtonStyle(compact: true))
            .disabled(model.loading)
        }
        .padding(.horizontal, 26)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private var content: some View {
        if model.loading && model.items.isEmpty {
            VStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(L("正在读取登录项与后台服务…"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(spacing: 14) {
                    if let error = model.errorText {
                        banner(error, color: Theme.warn, actionTitle: L("打开系统设置")) {
                            openAutomationSettings()
                        }
                    }
                    if let notice = model.notice {
                        banner(notice, color: Theme.accent, actionTitle: nil) {
                            model.notice = nil
                        }
                    }
                    if model.brokenCount > 0 {
                        brokenBanner
                    }

                    filterRow

                    ForEach(model.sections, id: \.kind) { section in
                        sectionCard(section)
                    }

                    if model.filtered.isEmpty && !model.loading && !model.items.isEmpty {
                        EmptyHint(symbol: "line.3.horizontal.decrease.circle",
                                  title: model.filter == .broken ? L("没有失效登录项") : L("没有匹配的登录项"),
                                  detail: model.query.isEmpty
                                      ? L("可以切换筛选条件或清空搜索")
                                      : L("没有符合当前搜索与筛选条件的项目"))
                            .frame(height: 150)
                    }

                    btmSection

                    if !model.backups.isEmpty {
                        backupsSection
                    }

                    if model.items.isEmpty && model.backups.isEmpty {
                        EmptyHint(symbol: "person.badge.key",
                                  title: L("没有找到登录项"),
                                  detail: L("当前没有第三方应用注册开机启动或后台服务"))
                            .frame(height: 190)
                    }
                }
                .padding(22)
            }
        }
    }

    private var brokenBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.warn)
            Text(L("发现 {0} 个失效登录项，指向的程序或关联应用已不存在",
                   [String(describing: (model.brokenCount))]))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if model.filter != .broken {
                Button(L("只查看失效")) {
                    model.filter = .broken
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }
            Button(L("移除全部失效项")) {
                pendingRemoval = .allBroken
            }
            .buttonStyle(GhostButtonStyle(compact: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.warn.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.warn.opacity(0.25), lineWidth: 1))
    }

    private var filterRow: some View {
        HStack(spacing: 8) {
            ForEach(LoginItemsModel.Filter.allCases) { filter in
                chip(filter)
            }
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
                TextField(L("搜索登录项"), text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surface(0.05)))
            .frame(width: 160)
            Text(L("已启用 {0} / {1} 项", [String(describing: (model.enabledCount)), String(describing: (model.items.count))]))
                .font(.system(size: 10))
                .foregroundStyle(Theme.textFaint)
        }
    }

    private func chip(_ filter: LoginItemsModel.Filter) -> some View {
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
            .background(Capsule().fill(selected ? Theme.surface(0.12) : Theme.surface(0.04)))
            .overlay(Capsule().strokeBorder(selected ? Theme.accent.opacity(0.45) : Theme.stroke, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var backupsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "archivebox")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textDim)
                Text(L("已移除的系统服务备份"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                Text(L("{0} 项", [String(describing: (model.backups.count))]))
                    .font(.numeric(10, weight: .medium))
                    .foregroundStyle(Theme.textFaint)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 1) {
                ForEach(model.backups) { backup in
                    HStack(spacing: 9) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(backup.label.isEmpty
                                 ? URL(fileURLWithPath: backup.originalPath).lastPathComponent
                                 : backup.label)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Text(backup.originalPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .font(.system(size: 9.5))
                                .foregroundStyle(Theme.textFaint)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 6)
                        Text(Format.date(backup.date))
                            .font(.system(size: 9.5))
                            .foregroundStyle(Theme.textFaint)
                        Button(L("恢复")) {
                            Task { await model.restoreBackup(backup) }
                        }
                        .buttonStyle(GhostButtonStyle(compact: true))
                        Button(L("删除备份")) { model.deleteBackup(backup) }
                            .buttonStyle(GhostButtonStyle(compact: true))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }
            }
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))

            Text(L("移除需要管理员权限的系统后台服务前，会在应用支持目录保留一份 plist 备份，可在此恢复。"))
                .font(.system(size: 10))
                .foregroundStyle(Theme.textFaint)
                .padding(.horizontal, 4)
        }
    }

    private var btmSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textDim)
                Text(L("系统登录项与后台项（只读）"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                if model.btmLoading {
                    ProgressView().controlSize(.small)
                } else if model.btmItems.isEmpty {
                    Button(L("读取后台项（需授权）")) {
                        Task { await model.loadBackgroundTasks() }
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                } else {
                    Button(L("在系统设置中管理")) { openLoginItemsSettings() }
                        .buttonStyle(GhostButtonStyle(compact: true))
                }
            }
            .padding(.horizontal, 4)

            if model.btmItems.isEmpty {
                Text(L("读取系统「登录项与扩展」后台项需要管理员授权，macOS 会弹出授权框；授权后仅在本页只读展示。"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
            } else {
                VStack(spacing: 1) {
                    ForEach(model.btmItems) { item in
                        HStack(spacing: 9) {
                            Image(systemName: item.enabled ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 11))
                                .foregroundStyle(item.enabled ? Theme.accent : Theme.textFaint)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(item.enabled ? Theme.text : Theme.textDim)
                                    .lineLimit(1)
                                Text(item.path ?? "")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(Theme.textFaint)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 6)
                            if item.targetMissing {
                                Tag(text: L("目标不存在"), color: Theme.warn)
                            }
                            Tag(text: item.type, color: Theme.textFaint)
                            Tag(text: item.enabled ? L("已启用") : L("已停用"),
                                color: item.enabled ? Theme.accent : Theme.textFaint)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                    }
                }
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))

                Text(L("这些项目由 macOS 后台任务管理（BTM）统一维护，此处只读展示，请到系统设置中开启或关闭。"))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func sectionCard(_ section: (kind: LoginItem.Kind, items: [LoginItem])) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: section.kind.icon)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textDim)
                Text(section.kind.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(section.kind.detail)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
                Spacer()
                Text(L("{0} 项", [String(describing: (section.items.count))]))
                    .font(.numeric(10, weight: .medium))
                    .foregroundStyle(Theme.textFaint)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 1) {
                ForEach(section.items) { item in
                    row(item)
                }
            }
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
        }
    }

    private func row(_ item: LoginItem) -> some View {
        HStack(spacing: 11) {
            if let appURL = item.appURL {
                AppIcon(url: appURL, size: 30)
            } else {
                IconBadge(symbol: item.kind.icon,
                          gradient: item.kind == .loginApp ? Theme.accentGradient : Theme.warmGradient,
                          size: 30)
            }

            VStack(alignment: .leading, spacing: 2) {
                FlowLayout(spacing: 5) {
                    Text(item.appName ?? item.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(item.enabled ? Theme.text : Theme.textDim)
                        .lineLimit(1)
                    if let appName = item.appName, appName != item.name {
                        Text(item.name)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textFaint)
                            .lineLimit(1)
                    }
                    if item.scope == "本机" {
                        Tag(text: L("本机"), color: Theme.warn)
                    }
                    if item.runAtLoad, item.enabled {
                        Tag(text: L("开机启动"), color: Theme.accent)
                    }
                    if item.keepAlive {
                        Tag(text: L("常驻"), color: Theme.secondary)
                    }
                    if let pid = item.pid {
                        Tag(text: L("运行中 · PID {0}", [String(describing: (pid))]), color: Theme.accent)
                    }
                    if let reason = item.brokenReason {
                        Tag(text: reason.tagTitle, color: Theme.warn)
                            .help(reason.tagHelp)
                    }
                    if let signature = item.signature {
                        Tag(text: signature, color: Theme.textFaint)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(detailPath(item))
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if model.busy.contains(item.id) {
                ProgressView().controlSize(.mini)
            }

            if item.kind == .loginApp {
                Text(item.hidden ? L("隐藏启动") : L("随系统启动"))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
            } else {
                Toggle("", isOn: Binding(
                    get: { item.enabled },
                    set: { value in
                        guard !model.busy.contains(item.id) else { return }
                        model.applyOptimistic(item, enabled: value)
                        Task { await model.setEnabled(item, enabled: value) }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Theme.accentDeep)
                .disabled(model.busy.contains(item.id))
                .accessibilityLabel(Text("\(item.enabled ? L("停用") : L("启用")) \(item.name)"))
                .help(item.enabled ? L("停用") : L("启用"))
            }

            Button {
                if prefs.confirmBeforeClean {
                    pendingRemoval = .single(item)
                } else {
                    Task { await model.remove(item) }
                }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
            .buttonStyle(.plain)
            .disabled(model.busy.contains(item.id))
            .help(L("移除"))
            .accessibilityLabel(L("移除 {0}", [String(describing: (item.name))]))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5.5)
    }

    private func detailPath(_ item: LoginItem) -> String {
        let raw = item.detail
        guard !raw.isEmpty else { return item.label ?? "—" }
        return raw.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func banner(_ text: String, color: Color, actionTitle: String?, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: color == Theme.warn ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(GhostButtonStyle(compact: true))
            } else {
                Button {
                    action()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textFaint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("关闭提示"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color.opacity(0.25), lineWidth: 1))
    }

    private func addLoginApp() {
        let panel = NSOpenPanel()
        panel.title = L("选择要开机启动的应用")
        panel.prompt = L("添加")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.addLoginApp(url: url) }
    }

    private func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - 类型展示文案

extension LoginItem.Kind {
    var icon: String {
        switch self {
        case .loginApp: return "app.badge.checkmark"
        case .launchAgent: return "gearshape.2"
        case .launchDaemon: return "gearshape.2.fill"
        }
    }

    var detail: String {
        switch self {
        case .loginApp: return L("登录系统后自动打开")
        case .launchAgent: return L("当前用户登录后运行")
        case .launchDaemon: return L("系统启动即在后台运行")
        }
    }
}

extension LoginItem.BrokenReason {
    var tagTitle: String {
        switch self {
        case .missingProgram: return L("程序缺失")
        case .missingApp: return L("应用已删除")
        case .missingAssociatedApp: return L("关联应用已删除")
        }
    }

    var tagHelp: String {
        switch self {
        case .missingProgram: return L("该登录项指向的程序已不存在，可以放心移除")
        case .missingApp: return L("该登录项指向的应用已被删除，可以放心移除")
        case .missingAssociatedApp: return L("该登录项所属的应用已被删除，可放心移除")
        }
    }
}

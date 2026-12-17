import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class LoginItemsModel: ObservableObject {
    enum Filter: String, CaseIterable, Identifiable {
        case all, loginApps, agents, daemons

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return L("全部")
            case .loginApps: return L("登录 App")
            case .agents: return L("启动代理")
            case .daemons: return L("启动守护")
            }
        }
    }

    @Published var items: [LoginItem] = []
    @Published var filter: Filter = .all
    @Published var loading = true
    @Published var busy: Set<String> = []
    @Published var errorText: String?
    @Published var notice: String?

    var filtered: [LoginItem] {
        switch filter {
        case .all: return items
        case .loginApps: return items.filter { $0.kind == .loginApp }
        case .agents: return items.filter { $0.kind == .launchAgent }
        case .daemons: return items.filter { $0.kind == .launchDaemon }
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

    func count(for filter: Filter) -> Int {
        switch filter {
        case .all: return items.count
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
        loading = false
    }

    func setEnabled(_ item: LoginItem, enabled: Bool) async {
        guard !busy.contains(item.id) else { return }
        busy.insert(item.id)
        let previous = item.enabled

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
            HistoryStore.shared.append(ActivityRecord(
                kind: .loginItem,
                title: L("移除登录项 {0}", [String(describing: (item.name))]),
                detail: item.kind == .loginApp ? L("从登录项中移除应用") : L("移除后台服务配置 {0}", [String(describing: (item.label ?? ""))]),
                freed: 0,
                itemCount: 1
            ))
            await load()
        } else {
            errorText = result.message.isEmpty ? L("操作失败") : result.message
        }
    }

    func addLoginApp(url: URL) async {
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
    @StateObject private var model = LoginItemsModel()
    @State private var pendingRemoval: LoginItem?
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
        .alert(item: $pendingRemoval) { item in
            Alert(
                title: Text(L("移除「{0}」？", [String(describing: (item.name))])),
                message: Text(item.kind == .loginApp
                             ? L("只是从登录项中移除，不会删除应用本体。")
                             : L("会删除后台服务的配置文件并停止运行，需要时可由应用重新创建。")),
                primaryButton: .destructive(Text(L("移除"))) {
                    Task { await model.remove(item) }
                },
                secondaryButton: .cancel(Text(L("取消")))
            )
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

                    filterRow

                    ForEach(model.sections, id: \.kind) { section in
                        sectionCard(section)
                    }

                    if model.items.isEmpty {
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

    private var filterRow: some View {
        HStack(spacing: 8) {
            ForEach(LoginItemsModel.Filter.allCases) { filter in
                chip(filter)
            }
            Spacer()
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
            IconBadge(symbol: item.kind.icon,
                      gradient: item.kind == .loginApp ? Theme.accentGradient : Theme.warmGradient,
                      size: 30)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(item.enabled ? Theme.text : Theme.textDim)
                        .lineLimit(1)
                    if item.scope == "本机" {
                        Tag(text: L("本机"), color: Theme.warn)
                    }
                    if item.runAtLoad, item.enabled {
                        Tag(text: L("开机启动"), color: Theme.accent)
                    }
                    if item.keepAlive {
                        Tag(text: L("常驻"), color: Theme.secondary)
                    }
                }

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
                    pendingRemoval = item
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

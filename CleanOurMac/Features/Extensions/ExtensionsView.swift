import SwiftUI

@MainActor
final class ExtensionsModel: ObservableObject {
    @Published var items: [HostExtension] = []
    @Published var filter: HostExtension.Kind?
    @Published var loading = true
    @Published var busy: Set<String> = []
    @Published var errorText: String?
    @Published var notice: String?

    var filtered: [HostExtension] {
        guard let filter else { return items }
        return items.filter { $0.kind == filter }
    }

    var sections: [(kind: HostExtension.Kind, items: [HostExtension])] {
        HostExtension.Kind.allCases.compactMap { kind in
            let matched = filtered.filter { $0.kind == kind }
            return matched.isEmpty ? nil : (kind, matched)
        }
    }

    var enabledCount: Int { items.filter { $0.enabled }.count }

    func count(for kind: HostExtension.Kind?) -> Int {
        guard let kind else { return items.count }
        return items.filter { $0.kind == kind }.count
    }

    func load() async {
        loading = true
        let outcome = await ExtensionScanner.scan()
        items = outcome.items
        errorText = outcome.error
        loading = false
    }

    func setEnabled(_ item: HostExtension, enabled: Bool) async {
        guard !busy.contains(item.id) else { return }
        if Preferences.shared.previewOnly {
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].enabled = item.enabled
            }
            errorText = L("试运行：不会实际更改扩展状态")
            return
        }
        busy.insert(item.id)
        let previous = item.enabled

        let result = await ExtensionScanner.setEnabled(item, enabled: enabled)
        if result.ok {
            notice = result.message
            errorText = nil
        } else {
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].enabled = previous
            }
            errorText = result.message
        }
        busy.remove(item.id)
    }

    /// 开关先行反馈，真正的系统调用在后台完成
    func applyOptimistic(_ item: HostExtension, enabled: Bool) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].enabled = enabled
    }
}

struct ExtensionsView: View {
    @StateObject private var model = ExtensionsModel()
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            content
        }
        .task {
            if model.items.isEmpty { await model.load() }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("扩展"))
                    .font(.display(26, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("管理访达、Safari、快速查看与 Spotlight 的第三方扩展"))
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
            } else {
                Text(L("已启用 {0} / {1} 项", [String(describing: (model.enabledCount)), String(describing: (model.items.count))]))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }

            Button {
                Task { await model.load() }
            } label: {
                Label(L("重新扫描"), systemImage: "arrow.clockwise")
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
                Text(L("正在读取已注册的扩展…"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(spacing: 14) {
                    if let error = model.errorText {
                        banner(error, color: Theme.warn) {
                            model.errorText = nil
                        }
                    }
                    if let notice = model.notice {
                        banner(notice, color: Theme.accent) {
                            model.notice = nil
                        }
                    }

                    filterRow

                    ForEach(model.sections, id: \.kind) { section in
                        sectionCard(section)
                    }

                    if model.items.isEmpty {
                        EmptyHint(symbol: "puzzlepiece.extension",
                                  title: L("没有找到第三方扩展"),
                                  detail: L("安装带扩展的应用后，这里会列出它们的扩展组件"))
                            .frame(height: 190)
                    }

                    footnote
                }
                .padding(22)
            }
        }
    }

    private var filterRow: some View {
        HStack(spacing: 8) {
            chip(nil)
            ForEach(HostExtension.Kind.allCases) { kind in
                chip(kind)
            }
            Spacer()
        }
    }

    private func chip(_ kind: HostExtension.Kind?) -> some View {
        let selected = model.filter == kind
        let title = kind?.title ?? L("全部")
        return Button {
            model.filter = kind
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                Text("\(model.count(for: kind))")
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

    private func sectionCard(_ section: (kind: HostExtension.Kind, items: [HostExtension])) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: section.kind.icon)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textDim)
                Text(section.kind.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text)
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

    private func row(_ item: HostExtension) -> some View {
        HStack(spacing: 11) {
            IconBadge(symbol: item.kind.icon,
                      gradient: item.enabled ? Theme.accentGradient : Theme.warmGradient,
                      size: 30)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.hostName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(item.enabled ? Theme.text : Theme.textDim)
                        .lineLimit(1)
                    Text(item.extensionName)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                    if !item.version.isEmpty {
                        Tag(text: "v\(item.version)", color: Theme.textFaint)
                    }
                }

                Text(detailPath(item))
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let point = item.extensionPoint, !point.isEmpty {
                    Text(L("扩展点：{0}", [String(describing: (point))]))
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.textFaint.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 8)

            if model.busy.contains(item.id) {
                ProgressView().controlSize(.mini)
            }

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
            .accessibilityLabel(Text("\(item.enabled ? L("停用") : L("启用")) \(item.hostName)"))
            .help(item.enabled ? L("停用扩展") : L("启用扩展"))

            Button {
                state.reveal(URL(fileURLWithPath: item.path).deletingLastPathComponent())
            } label: {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("在访达中显示"))
            .help(L("在访达中显示"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5.5)
    }

    private func detailPath(_ item: HostExtension) -> String {
        let host = item.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        guard !item.date.isEmpty else { return host }
        return "\(host) · \(item.date)"
    }

    private func banner(_ text: String, color: Color, action: @escaping () -> Void) -> some View {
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
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color.opacity(0.25), lineWidth: 1))
    }

    private var footnote: some View {
        Text(L("扩展开关通过系统的 pluginkit 生效，部分宿主应用需要重新启动后才会应用更改。"))
            .font(.system(size: 10))
            .foregroundStyle(Theme.textFaint)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

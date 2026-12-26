import SwiftUI
import AppKit

extension Notification.Name {
    /// 重新展示首次引导
    static let showOnboarding = Notification.Name("showOnboarding")
    /// 独立菜单栏 helper 请求打开设置窗口
    static let showSettingsRequested = Notification.Name("showSettingsRequested")
}

struct RootView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var prefs = Preferences.shared
    @StateObject private var scheduler = CleanScheduler.shared
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 观察系统「增强对比度 / 减弱透明度」变化并驱动整棵视图树重绘
    @StateObject private var display = DisplayOptions.shared

    @State private var fdStatus: FullDiskAccess.Status = .unknown
    @State private var hideAccessBanner = false
    @State private var failureNotice: CleanFailureNotice?
    @State private var showOnboarding = false
    /// 本次启动内访问过的模块：保留它们的视图与模型，切走再回来不重新扫描
    @State private var visitedModules: [Module] = [.dashboard]
    /// 缓存上限：超出的模块按最久未访问淘汰，避免模型与后台扫描无限堆积
    private let maxCachedModules = 6

    private var renderModules: [Module] {
        visitedModules.contains(state.module) ? visitedModules : visitedModules + [state.module]
    }

    /// 记录访问并把模块挪到“最近使用”末尾；超过上限时淘汰最久未访问的
    private func cacheModule(_ module: Module) {
        visitedModules.removeAll { $0 == module }
        visitedModules.append(module)

        var surplus = visitedModules.count - maxCachedModules
        guard surplus > 0 else { return }
        visitedModules.removeAll { cached in
            guard surplus > 0, cached != state.module else { return false }
            surplus -= 1
            return true
        }
    }

    var body: some View {
        ZStack {
            ambientBackground
            HStack(spacing: 0) {
                Sidebar()
                ZStack(alignment: .top) {
                    VStack(spacing: 0) {
                        globalBanners
                        ZStack {
                            // 已访问模块常驻视图树：扫描继续、结果与勾选状态保留
                            ForEach(renderModules) { module in
                                let active = module == state.module
                                moduleView(module)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .opacity(active ? 1 : 0)
                                    .zIndex(active ? 1 : 0)
                                    .allowsHitTesting(active)
                                    .disabled(!active)
                                    .accessibilityHidden(!active)
                            }
                        }
                        .animation(Motion.easeInOut(0.18, reduceMotion: reduceMotion), value: state.module)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let toast = state.toast {
                        ToastBanner(toast: toast) {
                            let action = toast.action
                            state.toast = nil
                            action?()
                        }
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(Motion.easeInOut(0.25, reduceMotion: reduceMotion), value: state.toast?.id)
            }
        }
        .background(WindowDragConfigurator())
        .preferredColorScheme(.dark)
        .onAppear {
            fdStatus = FullDiskAccess.probe()
            state.refreshTrash()
            if !prefs.onboardingDone {
                showOnboarding = true
            }
            if MenuBarShared.consumeOpenSettingsRequest() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { openSettings() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showSettingsRequested)) { _ in
            guard MenuBarShared.consumeOpenSettingsRequest() else { return }
            openSettings()
        }
        .onChange(of: state.module) { _, _ in
            state.refreshTrash()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refreshTrash()
            // 从系统设置授权返回后立即刷新权限横幅，无需重启应用
            let status = FullDiskAccess.probe()
            if status != fdStatus {
                fdStatus = status
                if status == .granted { hideAccessBanner = false }
            }
        }
        .onDisappear {
            // 主窗口关闭后只留在状态栏，不占 Dock
            DockVisibility.hideDockIcon()
        }
        .onChange(of: state.module) { _, module in
            cacheModule(module)
        }
        .onReceive(NotificationCenter.default.publisher(for: .cleanReportDidFail)) { note in
            failureNotice = note.object as? CleanFailureNotice
        }
        .onReceive(NotificationCenter.default.publisher(for: .trashDidReceiveApp)) { note in
            guard let request = note.object as? UninstallRequest else { return }
            state.uninstallRequest = request
            state.module = .uninstaller
            state.showToast(L("{0} 已移到废纸篓，可以顺带清理残留", [String(describing: (request.appName))]))
        }
        .onReceive(NotificationCenter.default.publisher(for: .showOnboarding)) { _ in
            showOnboarding = true
        }
        .overlay {
            // 用浮层而不是 sheet：macOS 上 sheet 挂着时退出请求会被系统当成“已取消”
            if let notice = failureNotice {
                modalBackdrop {
                    FailureSheet(report: notice.report, onClose: { failureNotice = nil })
                }
            } else if showOnboarding {
                modalBackdrop {
                    OnboardingView(onClose: { showOnboarding = false })
                        .environmentObject(state)
                }
            }
        }
        .animation(Motion.easeInOut(0.18, reduceMotion: reduceMotion), value: showOnboarding)
        .animation(Motion.easeInOut(0.18, reduceMotion: reduceMotion), value: failureNotice?.id)
    }

    /// 深紫渐变底 + 底部洋红、右上紫蓝与中心粉色氛围光
    private var ambientBackground: some View {
        ZStack {
            LinearGradient(
                colors: [Color(light: 0xF7F3FD, dark: 0x4C1478),
                         Color(light: 0xF3EEFB, dark: 0x260C48),
                         Color(light: 0xF6F1FC, dark: 0x17062E)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            RadialGradient(colors: [Color(light: 0xE9C7FA, dark: 0xE23BB8).opacity(0.42), .clear],
                           center: .bottom, startRadius: 20, endRadius: 620)
            RadialGradient(colors: [Color(light: 0xD8D2FF, dark: 0x7B5CFF).opacity(0.34), .clear],
                           center: .topTrailing, startRadius: 20, endRadius: 540)
            RadialGradient(colors: [Color(light: 0xF6D2E8, dark: 0xFF5FA8).opacity(0.20), .clear],
                           center: .center, startRadius: 40, endRadius: 480)
        }
        .ignoresSafeArea()
    }

    /// 浮层弹窗的统一外框：半透明遮罩 + 圆角 + 阴影
    private func modalBackdrop<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
            content()
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Theme.stroke, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.38), radius: 28, y: 12)
        }
        .transition(.opacity)
    }

    @ViewBuilder
    private var globalBanners: some View {
        VStack(spacing: 8) {
            if scheduler.needsReinstall {
                Banner(
                    symbol: "arrow.down.app",
                    title: L("计划清理需要重新安装"),
                    detail: L("请将 CleanOurMac 移动到「应用程序」文件夹后重新打开，计划清理会自动恢复"),
                    tone: .warning,
                    actionTitle: L("在访达中显示"),
                    action: { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) },
                    onDismiss: nil
                )
            }
            if fdStatus == .denied && !hideAccessBanner {
                Banner(
                    symbol: "lock.shield",
                    title: L("未获得完全磁盘访问权限"),
                    detail: L("邮件、Safari、其他用户数据等受保护目录不会被扫描，结果可能偏少。"),
                    tone: .warning,
                    actionTitle: L("去授权"),
                    action: { FullDiskAccess.openSettings() },
                    onDismiss: { hideAccessBanner = true }
                )
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
    }

    @ViewBuilder
    private func moduleView(_ module: Module) -> some View {
        switch module {
        case .dashboard: DashboardView()
        case .smartCare: SmartCareView()
        case .cleanup: CleanupView()
        case .largeFiles: LargeFilesView()
        case .duplicates: DuplicatesView()
        case .similarImages: SimilarImagesView()
        case .privacy: PrivacyView()
        case .mailAttachments: MailAttachmentsView()
        case .uninstaller: UninstallerView()
        case .updater: UpdaterView()
        case .loginItems: LoginItemsView()
        case .extensions: ExtensionsView()
        case .spaceLens: SpaceLensView()
        case .optimize: OptimizeView()
        case .status: StatusView()
        case .activity: ActivityView()
        }
    }
}

private struct ToastBanner: View {
    let toast: ToastMessage
    let onAction: () -> Void

    @ObservedObject private var display = DisplayOptions.shared

    var body: some View {
        HStack(spacing: 10) {
            Text(toast.text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.text)
            if let actionTitle = toast.actionTitle {
                Rectangle()
                    .fill(Theme.stroke)
                    .frame(width: 1, height: 14)
                Button(actionTitle, action: onAction)
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(
            Capsule().fill(.ultraThinMaterial)
                .opacity(display.reduceTransparency ? 0 : 1)
        )
        .background(
            Capsule().fill(Color(light: 0xFFFFFF, dark: 0x141C28).opacity(display.reduceTransparency ? 1 : 0.72))
        )
        .overlay(
            Capsule().strokeBorder(
                LinearGradient(colors: [Theme.accent.opacity(0.35), Theme.stroke.opacity(0.5)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1
            )
        )
        .shadow(color: .black.opacity(0.40), radius: 20, y: 10)
        .shadow(color: Theme.accent.opacity(0.14), radius: 18, y: 0)
    }
}

// MARK: - 侧边栏

/// 侧栏：带文字标签与可展开分组（默认全部展开），顶层只保留 8 个分类入口
/// 支持折叠成 64 pt 图标轨（⌃⌘S 或头部按钮），磁盘占用卡片放在导航列表上方
struct Sidebar: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var display = DisplayOptions.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 手风琴模式：默认全部收起，最多同时展开一个分组；展开状态会记住
    @AppStorage("expandedNavGroup") private var expandedGroup: String = ""

    private var collapsed: Bool { state.sidebarCollapsed }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !collapsed {
                diskFooter
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(NavTree.entries.enumerated()), id: \.element.id) { index, entry in
                        entryView(entry)
                        if index == 1 {
                            Rectangle()
                                .fill(Theme.stroke)
                                .frame(height: 1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                    }
                }
                .padding(.horizontal, collapsed ? 8 : 10)
                .padding(.top, 4)
                .padding(.bottom, 12)
            }
            // 底部轻微渐隐，提示列表还能继续滚动
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.93),
                        .init(color: .clear, location: 0.995)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            )
        }
        .frame(width: collapsed ? 64 : 212)
        .background(sidebarBackground)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.stroke).frame(width: 1)
        }
        .onChange(of: state.module) { _, module in
            // 通过快捷键等方式跳到折叠分组里的模块时，自动展开该分组（同时收起其他分组）
            for entry in NavTree.entries {
                if case .group(let group) = entry, group.modules.contains(module) {
                    if expandedGroup != group.id {
                        expandedGroup = group.id
                    }
                }
            }
        }
    }

    /// 磨砂玻璃侧栏：透出底层紫色渐变与氛围光；开启「减弱透明度」时改用实色
    @ViewBuilder
    private var sidebarBackground: some View {
        ZStack {
            if display.reduceTransparency {
                Rectangle().fill(Theme.backgroundLift)
            } else {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(Theme.backgroundLift.opacity(0.22))
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func entryView(_ entry: NavEntry) -> some View {
        switch entry {
        case .module(let module):
            SidebarItem(module: module, isSelected: state.module == module, indent: 0, collapsed: collapsed) {
                state.module = module
            }
        case .group(let group):
            let isExpanded = expandedGroup == group.id && !collapsed
            VStack(alignment: .leading, spacing: 2) {
                SidebarGroupHeader(group: group, isExpanded: isExpanded, collapsed: collapsed) {
                    if collapsed {
                        // 折叠态点击分组：展开侧栏并直接打开该分组
                        state.sidebarCollapsed = false
                        expandedGroup = group.id
                    } else {
                        // 手风琴切换：展开当前分组时自动收起其他分组
                        expandedGroup = isExpanded ? "" : group.id
                    }
                }
                if isExpanded {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(group.modules) { module in
                            SidebarItem(module: module, isSelected: state.module == module, indent: 14, collapsed: false) {
                                state.module = module
                            }
                        }
                    }
                    // 只做原地淡入，避免子项从侧栏顶端滑入
                    .transition(.opacity)
                }
            }
            .animation(Motion.easeInOut(0.2, reduceMotion: reduceMotion), value: expandedGroup)
        }
    }

    @ViewBuilder
    private var header: some View {
        if collapsed {
            VStack(spacing: 10) {
                Image(nsImage: AppInfo.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 32, height: 32)
                    .shadow(color: Color(hex: 0xC13BFF).opacity(0.45), radius: 8, y: 2)
                collapseButton
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 34)
            .padding(.bottom, 12)
        } else {
            HStack(spacing: 8) {
                Image(nsImage: AppInfo.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 32, height: 32)
                    .shadow(color: Color(hex: 0xC13BFF).opacity(0.45), radius: 8, y: 2)

                VStack(alignment: .leading, spacing: 1) {
                    Text("CleanOurMac")
                        .font(.display(13.5, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(AppInfo.versionText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                collapseButton
            }
            .padding(.horizontal, 14)
            .padding(.top, 34)
            .padding(.bottom, 14)
        }
    }

    private var collapseButton: some View {
        Button {
            withAnimation(Motion.easeInOut(0.2, reduceMotion: reduceMotion)) {
                state.sidebarCollapsed.toggle()
            }
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(collapsed ? L("显示边栏（⌃⌘S）") : L("隐藏边栏（⌃⌘S）"))
        .accessibilityLabel(Text(collapsed ? L("显示边栏") : L("隐藏边栏")))
    }

    private var diskFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(state.disk.usedRatio > 0.85 ? Theme.warn : Theme.accent)
                    .frame(width: 6, height: 6)
                    .shadow(color: (state.disk.usedRatio > 0.85 ? Theme.warn : Theme.accent).opacity(0.7), radius: 4)
                Text(L("磁盘空间"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                Spacer()
                Text("\(Int(state.disk.usedRatio * 100))%")
                    .font(.numeric(12, weight: .bold))
                    .foregroundStyle(state.disk.usedRatio > 0.85 ? Theme.warn : Theme.accent)
            }
            MeterBar(value: state.disk.usedRatio,
                     gradient: state.disk.usedRatio > 0.85 ? Theme.warmGradient : Theme.accentGradient,
                     height: 5,
                     label: L("磁盘空间"))
            Text(L("剩余 {0} / 共 {1}", [String(describing: (Format.bytes(state.disk.free))), String(describing: (Format.bytes(state.disk.total)))]))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textFaint)
        }
        .card(padding: 12, radius: 14)
    }
}

/// 分组标题：可点击展开 / 收起子项；折叠态只显示彩色分组图标
private struct SidebarGroupHeader: View {
    let group: NavGroup
    let isExpanded: Bool
    var collapsed: Bool = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                // 与二级模块图标同一套徽标：深色饱和渐变底 + 白字图标
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(group.badgeGradient)
                    Image(systemName: group.icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 24, height: 24)
                .shadow(color: group.badgeTint.opacity(0.40), radius: 4, y: 2)

                if !collapsed {
                    Text(group.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.textDim)

                    Spacer()

                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.textFaint)
                        .rotationEffect(.degrees(isExpanded ? 0 : -90))
                        .animation(Motion.easeInOut(0.18, reduceMotion: reduceMotion), value: isExpanded)
                }
            }
            .frame(maxWidth: collapsed ? .infinity : nil)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(hovering ? Theme.surface(0.06) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(group.title)
        .accessibilityLabel(Text(group.title))
        .accessibilityValue(Text(collapsed ? L("已收起") : (isExpanded ? L("已展开") : L("已收起"))))
        .accessibilityAddTraits(.isHeader)
    }
}

private struct SidebarItem: View {
    let module: Module
    let isSelected: Bool
    var indent: CGFloat = 0
    var collapsed: Bool = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                // 模块徽标保留各自的颜色：选中时只加白色描边和投影，不换成主题色或白色
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(module.badgeGradient)
                    Image(systemName: module.icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 24, height: 24)
                .overlay(
                    // 选中时用深色细描边和投影把徽标从胶囊上托起来，不用白色外框
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.black.opacity(isSelected ? 0.30 : 0), lineWidth: 1)
                )
                .shadow(color: isSelected ? Color.black.opacity(0.38) : module.badgeTint.opacity(0.40),
                        radius: isSelected ? 3 : 4, y: isSelected ? 1 : 2)

                if !collapsed {
                    Text(module.title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.white : Theme.textDim)
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: collapsed ? .infinity : nil)
            .padding(.horizontal, collapsed ? 0 : 9)
            .padding(.vertical, collapsed ? 8 : 6.5)
            .padding(.leading, collapsed ? 0 : indent)
            .background {
                if isSelected {
                    // 选中胶囊不再加白色描边，靠渐变本身与外发光区分
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Theme.accentGradient)
                        .shadow(color: Color(hex: 0xC13BFF).opacity(0.55), radius: 10, y: 3)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Theme.surface(0.06))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: hovering)
        .help(module.title)
        .accessibilityLabel(Text(module.title))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// 允许拖动窗口空白处移动窗口，弥补隐藏标题栏后没有拖拽区的问题
private struct WindowDragConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            view.window?.isMovableByWindowBackground = true
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            nsView.window?.isMovableByWindowBackground = true
        }
    }
}

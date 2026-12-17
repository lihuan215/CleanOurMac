import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications

struct SettingsView: View {
    @ObservedObject private var prefs = Preferences.shared
    @StateObject private var scheduler = CleanScheduler.shared
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView(prefs: prefs)
                .tabItem { Label(L("通用"), systemImage: "gearshape") }
                .tag(0)
            PermissionSettingsView()
                .tabItem { Label(L("权限"), systemImage: "lock.shield") }
                .tag(1)
            ScheduleSettingsView(prefs: prefs, scheduler: scheduler)
                .tabItem { Label(L("通知与计划"), systemImage: "bell.badge") }
                .tag(2)
            ExclusionSettingsView()
                .tabItem { Label(L("排除项"), systemImage: "eye.slash") }
                .tag(3)
            AboutSettingsView(prefs: prefs, scheduler: scheduler)
                .tabItem { Label(L("关于"), systemImage: "info.circle") }
                .tag(4)
        }
        .frame(width: 600, height: 470)
        .background(Theme.background)
        .preferredColorScheme(.dark)
    }
}

// MARK: - 通用

private struct GeneralSettingsView: View {
    @ObservedObject var prefs: Preferences
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section(L("清理行为")) {
                Toggle(L("清理前再次确认"), isOn: $prefs.confirmBeforeClean)
                Toggle(L("试运行：只预览，不删除"), isOn: $prefs.previewOnly)
                Text(L("开启后所有清理只列出将被删除的条目，适合第一次使用或核对规则。"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            }

            Section(L("菜单栏")) {
                Toggle(L("在菜单栏显示 CPU、内存与网络"), isOn: $prefs.menuBarShowsMetrics)
                if prefs.menuBarShowsMetrics {
                    Toggle(L("显示 CPU"), isOn: $prefs.menuBarShowsCPU)
                    Toggle(L("显示内存"), isOn: $prefs.menuBarShowsMemory)
                    Toggle(L("显示网络速度"), isOn: $prefs.menuBarShowsNetwork)
                }
            }

            Section(L("应用更新")) {
                Toggle(L("在 App Store 中自动点击更新（需要辅助功能权限）"), isOn: $prefs.appStoreAutoUpdate)
                Text(L("开启后会尝试通过辅助功能自动点击 App Store 的「更新」按钮；关闭时只打开 App Store 更新页，由你手动确认。"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            }

            Section(L("启动")) {
                Toggle(L("登录时自动打开 CleanOurMac"), isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, value in
                        setLaunchAtLogin(value)
                    }
                if let loginError {
                    Text(loginError)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.warn)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = L("无法更新登录项：{0}", [String(describing: (error.localizedDescription))])
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

// MARK: - 权限

private struct PermissionSettingsView: View {
    @State private var fdStatus: FullDiskAccess.Status = .unknown
    @State private var automationDenied = false

    var body: some View {
        Form {
            Section(L("完全磁盘访问")) {
                HStack(spacing: 10) {
                    Image(systemName: fdStatus == .granted ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(fdStatus == .granted ? Theme.accent : Theme.warn)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(fdStatus.title)
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(L("用于读取邮件附件、浏览器数据与其他用户目录。未授权时这些目录会被跳过。"))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textFaint)
                    }
                    Spacer()
                    Button(L("去授权")) { FullDiskAccess.openSettings() }
                }
                ForEach(FullDiskAccess.protectedLocations, id: \.self) { path in
                    Text(path)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Theme.textFaint)
                }
            }

            Section(L("自动化")) {
                HStack(spacing: 10) {
                    Image(systemName: automationDenied ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                        .foregroundStyle(automationDenied ? Theme.warn : Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(automationDenied ? L("未允许控制 System Events") : L("按需授权"))
                        Text(L("读取与删除登录 App 需要控制 System Events；后台服务不需要这项权限。"))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textFaint)
                    }
                    Spacer()
                    Button(L("系统设置")) {
                        NSWorkspace.shared.open(URL(
                            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
                        )!)
                    }
                }
            }

            Section {
                Text(L("授权后需要重新扫描才会包含受保护目录；应用不会上传任何文件内容。"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear {
            fdStatus = FullDiskAccess.probe()
            automationDenied = UserDefaults.standard.bool(forKey: "automationDenied")
        }
    }
}

// MARK: - 通知与计划

private struct ScheduleSettingsView: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var scheduler: CleanScheduler

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined

    private var notificationStatusText: String {
        switch notificationStatus {
        case .authorized: return L("通知权限已允许")
        case .denied: return L("通知已被系统拒绝，需要在系统设置里重新开启")
        case .provisional, .ephemeral: return L("已允许临时通知")
        case .notDetermined: return L("尚未授权，开启后会弹出系统通知请求")
        @unknown default: return L("通知状态未知")
        }
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    bySettingHour: prefs.scheduledHour,
                    minute: prefs.scheduledMinute,
                    second: 0,
                    of: Date()
                ) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                prefs.scheduledHour = parts.hour ?? 10
                prefs.scheduledMinute = parts.minute ?? 0
                scheduler.updateSchedule()
            }
        )
    }

    var body: some View {
        Form {
            Section(L("通知")) {
                Toggle(L("清理完成后发送通知"), isOn: $prefs.notificationsEnabled)
                    .onChange(of: prefs.notificationsEnabled) { _, enabled in
                        guard enabled else { return }
                        Task { await refreshNotificationStatus(requestIfNeeded: true) }
                    }
                Text(L("通知只包含释放空间与条目数量，不包含文件路径。"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
                HStack(spacing: 8) {
                    Image(systemName: notificationStatus == .authorized ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(notificationStatus == .authorized ? Theme.accent : Theme.warn)
                    Text(notificationStatusText)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if notificationStatus == .denied {
                        Button(L("系统设置")) {
                            NSWorkspace.shared.open(URL(
                                string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
                            )!)
                        }
                        .buttonStyle(GhostButtonStyle(compact: true))
                    }
                }
            }

            Section(L("计划清理")) {
                Toggle(L("每天自动执行一次智能清理"), isOn: $prefs.scheduledEnabled)
                    .onChange(of: prefs.scheduledEnabled) { _, _ in
                        scheduler.updateSchedule()
                    }
                DatePicker(L("执行时间"), selection: timeBinding, displayedComponents: .hourAndMinute)
                    .disabled(!prefs.scheduledEnabled)
                Text(scheduler.statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
                if let last = prefs.lastScheduledRun {
                    Text(L("上次计划清理：{0}", [String(describing: (last.formatted(date: .abbreviated, time: .shortened)))]))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textFaint)
                }
                if let error = scheduler.errorText {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.warn)
                }
                if scheduler.needsReinstall {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.warn)
                        Text(L("请将 CleanOurMac 移动到「应用程序」文件夹后重新打开，计划清理会自动恢复"))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.warn)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button(L("在访达中显示")) {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }
                        .buttonStyle(GhostButtonStyle(compact: true))
                    }
                }
            }

            Section {
                Text(L("计划任务通过登录项触发，只清理“安全且默认勾选”的规则，并自动跳过运行中的浏览器。"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear {
            scheduler.refreshStatus()
            scheduler.reconcileIfNeeded()
        }
        .task { await refreshNotificationStatus(requestIfNeeded: false) }
    }

    /// 刷新系统通知授权状态；用户主动打开开关时顺带发起一次授权请求
    private func refreshNotificationStatus(requestIfNeeded: Bool) async {
        notificationStatus = await CleanScheduler.notificationAuthorizationStatus()
        if requestIfNeeded, notificationStatus == .notDetermined {
            _ = await CleanScheduler.requestNotificationPermission()
            notificationStatus = await CleanScheduler.notificationAuthorizationStatus()
        }
    }
}

// MARK: - 排除项

private struct ExclusionSettingsView: View {
    @State private var paths: [String] = ExclusionStore.shared.allPaths
    @State private var rules: [ScanRule] = ScanRule.catalog()
    @State private var excludedRules: Set<String> = Set(ExclusionStore.shared.allRuleIDs)

    var body: some View {
        Form {
            Section {
                if paths.isEmpty {
                    emptyFolderRow
                } else {
                    ForEach(paths, id: \.self) { path in
                        folderRow(path)
                    }
                }
            } header: {
                HStack {
                    Text(L("排除的文件夹"))
                    Spacer()
                    Button {
                        addFolder()
                    } label: {
                        Label(L("添加文件夹"), systemImage: "plus")
                    }
                    .buttonStyle(GhostButtonStyle(compact: true))
                }
            } footer: {
                Text(L("这些位置不会被任何模块扫描或删除"))
            }

            Section {
                ForEach(rules) { rule in
                    ruleRow(rule)
                }
            } header: {
                HStack {
                    Text(L("扫描规则"))
                    Spacer()
                    if !excludedRules.isEmpty {
                        Button(L("恢复默认")) {
                            resetRules()
                        }
                        .buttonStyle(GhostButtonStyle(compact: true))
                        .help(L("重新启用所有扫描规则"))
                    }
                }
            } footer: {
                Text(L("关闭开关后，对应规则将不再参与扫描与清理。例如你希望保留系统级缓存，可以在这里关掉对应规则。"))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
    }

    // MARK: - 文件夹行

    private var emptyFolderRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Theme.accent.opacity(0.14))
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(L("还没有排除项"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(L("把不想被清理的目录加进来，扫描时会自动跳过"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer(minLength: 0)
        }
    }

    private func folderRow(_ path: String) -> some View {
        let url = URL(fileURLWithPath: path)
        let exists = FileManager.default.fileExists(atPath: path)
        let displayPath = path.hasPrefix(NSHomeDirectory())
            ? "~" + path.dropFirst(NSHomeDirectory().count)
            : path
        return HStack(spacing: 10) {
            Image(systemName: "folder.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(exists ? Theme.accent : Theme.textFaint)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((exists ? Theme.accent : Theme.textFaint).opacity(0.14))
                )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if !exists {
                        Tag(text: L("文件夹不存在"), color: Theme.warn)
                    }
                }
                Text(displayPath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
            }
            Spacer(minLength: 8)
            if exists {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "arrow.right.circle")
                        .font(.system(size: 13))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textDim)
                .accessibilityLabel(Text(L("在访达中显示")))
                .help(L("在访达中显示"))
            }
            Button {
                ExclusionStore.shared.remove(path: path)
                paths = ExclusionStore.shared.allPaths
            } label: {
                Image(systemName: "minus.circle")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textFaint)
            .accessibilityLabel(Text(L("移除排除项 {0}", [String(describing: (path))])))
            .help(L("移除排除项"))
        }
    }

    // MARK: - 规则行

    private func ruleRow(_ rule: ScanRule) -> some View {
        let enabled = !excludedRules.contains(rule.id)
        return HStack(spacing: 10) {
            IconBadge(symbol: rule.icon,
                      gradient: rule.risk == .caution ? Theme.warmGradient : Theme.groupGradient(rule.group),
                      size: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(L(rule.name))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Tag(text: rule.risk == .safe ? L("安全") : L("需确认"),
                        color: rule.risk == .safe ? Theme.accent : Theme.warn)
                }
                Text(L(rule.subtitle))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { !excludedRules.contains(rule.id) },
                set: { value in
                    if value {
                        ExclusionStore.shared.removeRule(rule.id)
                        excludedRules.remove(rule.id)
                    } else {
                        ExclusionStore.shared.addRule(rule.id)
                        excludedRules.insert(rule.id)
                    }
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel(Text(L(rule.name)))
        }
        .opacity(enabled ? 1 : 0.6)
    }

    private func resetRules() {
        for id in excludedRules {
            ExclusionStore.shared.removeRule(id)
        }
        excludedRules.removeAll()
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = L("排除")
        panel.message = L("选择不希望被扫描或清理的文件夹")
        if panel.runModal() == .OK {
            for url in panel.urls {
                ExclusionStore.shared.add(path: url.path)
            }
            paths = ExclusionStore.shared.allPaths
        }
    }
}

// MARK: - 关于

private struct AboutSettingsView: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var scheduler: CleanScheduler
    @Environment(\.openWindow) private var openWindow
    @State private var exportNote: String?

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: AppInfo.icon)
                .resizable()
                .frame(width: 72, height: 72)

            VStack(spacing: 3) {
                Text(AppInfo.name)
                    .font(.display(19, weight: .bold))
                Text(L("版本 {0}（{1}）", [String(describing: (AppInfo.version)), String(describing: (AppInfo.build))]))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
            }

            Text(L("清理缓存与残留、整理大文件与重复内容、管理登录项与扩展。个人文件默认进入废纸篓，系统级项目需管理员授权并永久删除。"))
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textDim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            Text(L("文件均在本机处理，不会上传任何内容；只有检查应用更新时会访问对应的更新源。"))
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textFaint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            Link(L("GitHub 仓库"), destination: URL(string: "https://github.com/lihuan215/CleanOurMac")!)
                .font(.system(size: 10.5))

            HStack(spacing: 10) {
                Button(L("重新查看首次引导")) {
                    prefs.onboardingDone = false
                    DockVisibility.showDockIcon()
                    openWindow(id: "main")
                    NotificationCenter.default.post(name: .showOnboarding, object: nil)
                }
                .buttonStyle(GhostButtonStyle(compact: true))

                Button(L("导出诊断日志")) {
                    exportDiagnostics()
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }

            if let exportNote {
                Text(exportNote)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }

            Text(L("计划任务状态：{0}", [String(describing: (scheduler.statusText))]))
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textFaint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }

    /// 导出运行时信息并在访达中定位文件，方便用户附在反馈里
    private func exportDiagnostics() {
        guard let file = Diagnostics.export() else {
            exportNote = L("导出失败，请检查下载目录是否可写")
            return
        }
        exportNote = L("已导出到下载目录：{0}", [String(describing: (file.lastPathComponent))])
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}

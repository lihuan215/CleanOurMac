import SwiftUI
import AppKit

enum Module: String, CaseIterable, Identifiable {
    case dashboard
    case smartCare
    case cleanup
    case largeFiles
    case duplicates
    case similarImages
    case privacy
    case mailAttachments
    case uninstaller
    case updater
    case loginItems
    case extensions
    case spaceLens
    case optimize
    case status
    case activity

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return L("概览")
        case .smartCare: return L("智能扫描")
        case .cleanup: return L("系统垃圾")
        case .largeFiles: return L("大文件")
        case .duplicates: return L("重复文件")
        case .similarImages: return L("相似图片")
        case .privacy: return L("隐私清理")
        case .mailAttachments: return L("邮件附件")
        case .uninstaller: return L("应用卸载")
        case .updater: return L("应用更新")
        case .loginItems: return L("登录项")
        case .extensions: return L("扩展")
        case .spaceLens: return L("磁盘分析")
        case .optimize: return L("系统维护")
        case .status: return L("系统状态")
        case .activity: return L("活动记录")
        }
    }

    var subtitle: String {
        switch self {
        case .dashboard: return L("一键体检与快捷入口")
        case .smartCare: return L("一次扫描完成全面体检")
        case .cleanup: return L("系统垃圾、缓存与残留")
        case .largeFiles: return L("找出最占空间的大文件")
        case .duplicates: return L("识别内容完全相同的文件")
        case .similarImages: return L("整理连拍与高度相似的照片")
        case .privacy: return L("浏览记录、最近项目与剪贴板")
        case .mailAttachments: return L("清理邮件下载的附件")
        case .uninstaller: return L("彻底移除应用及残留")
        case .updater: return L("检查已安装应用的新版本")
        case .loginItems: return L("管理开机启动与后台服务")
        case .extensions: return L("访达、Safari 与快速查看扩展")
        case .spaceLens: return L("可视化磁盘占用")
        case .optimize: return L("维护任务与系统调优")
        case .status: return L("实时性能监控")
        case .activity: return L("清理与维护历史")
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "sparkles"
        case .smartCare: return "wand.and.stars"
        case .cleanup: return "bubbles.and.sparkles"
        case .largeFiles: return "externaldrive.fill"
        case .duplicates: return "doc.on.doc"
        case .similarImages: return "photo.on.rectangle.angled"
        case .privacy: return "hand.raised"
        case .mailAttachments: return "envelope.open"
        case .uninstaller: return "trash.slash"
        case .updater: return "arrow.down.circle"
        case .loginItems: return "person.badge.key"
        case .extensions: return "puzzlepiece.extension"
        case .spaceLens: return "square.grid.3x3.topleft.filled"
        case .optimize: return "bolt.badge.clock"
        case .status: return "waveform.path.ecg"
        case .activity: return "clock.arrow.circlepath"
        }
    }
}

/// 可展开的导航分组：清理、空间整理等归类到同一个父级下，减少侧栏顶层条目
struct NavGroup: Identifiable {
    let id: String
    let title: String
    let icon: String
    let modules: [Module]
    /// 分组徽标底色：单独指定，不与任何子项重色，避免展开后相邻图标同色
    let badgeHex: UInt32

    var tint: Color { modules.first?.tint ?? Theme.accent }

    var badgeTint: Color { Color(hex: badgeHex) }
    var badgeGradient: LinearGradient {
        LinearGradient(colors: [badgeTint, badgeTint.opacity(0.78)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// 侧栏导航项：单个模块，或一个可展开的分组
enum NavEntry: Identifiable {
    case module(Module)
    case group(NavGroup)

    var id: String {
        switch self {
        case .module(let module): return "m-\(module.id)"
        case .group(let group): return "g-\(group.id)"
        }
    }
}

/// 侧栏导航树，顺序即展示顺序（对齐 CleanMyMac 的顶层分类 + 可展开子项）
enum NavTree {
    static let entries: [NavEntry] = [
        .module(.dashboard),
        .module(.smartCare),
        .group(NavGroup(id: "clean", title: L("清理"), icon: "bubbles.and.sparkles.fill",
                        modules: [.cleanup, .mailAttachments, .privacy], badgeHex: 0xB4690E)),
        .group(NavGroup(id: "space", title: L("空间整理"), icon: "square.grid.3x3.fill",
                        modules: [.largeFiles, .duplicates, .similarImages, .spaceLens], badgeHex: 0x7A45C9)),
        .group(NavGroup(id: "apps", title: L("应用管理"), icon: "square.stack.3d.up.fill",
                        modules: [.uninstaller, .updater, .loginItems, .extensions], badgeHex: 0x0D8F9C)),
        .group(NavGroup(id: "perf", title: L("性能优化"), icon: "bolt.fill",
                        modules: [.optimize, .status], badgeHex: 0x2C6FD8)),
        .module(.activity)
    ]
}

struct DiskInfo {
    var total: Int64 = 0
    var free: Int64 = 0

    var used: Int64 { max(0, total - free) }
    var usedRatio: Double { total > 0 ? Double(used) / Double(total) : 0 }

    static func current() -> DiskInfo {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return DiskInfo() }
        return DiskInfo(
            total: Int64(values.volumeTotalCapacity ?? 0),
            free: Int64(values.volumeAvailableCapacityForImportantUsage ?? 0)
        )
    }
}

/// 底部提示条：可附带一个快捷动作（如「清空废纸篓」）
struct ToastMessage: Identifiable {
    let id = UUID()
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?
}

final class AppState: ObservableObject {
    @Published var module: Module = .dashboard
    @Published var disk: DiskInfo = .current()
    @Published var toast: ToastMessage?
    @Published var trash: TrashService.Snapshot = .init()
    /// 侧栏是否折叠成 64 pt 图标轨（记住上次选择）
    @Published var sidebarCollapsed: Bool = UserDefaults.standard.bool(forKey: "sidebarCollapsed") {
        didSet { UserDefaults.standard.set(sidebarCollapsed, forKey: "sidebarCollapsed") }
    }

    /// 废纸篓监看发现的“应用已被删除、还有残留”的请求
    @Published var uninstallRequest: UninstallRequest?

    func refreshDisk() {
        disk = DiskInfo.current()
    }

    /// 后台统计废纸篓条目与体积，完成后刷新界面
    func refreshTrash() {
        Task.detached(priority: .utility) {
            let snapshot = TrashService.snapshot()
            await MainActor.run { [weak self] in self?.trash = snapshot }
        }
    }

    /// 弹出底部提示；`offerEmptyTrash` 为真时附带「清空废纸篓」快捷动作
    func showToast(_ text: String, offerEmptyTrash: Bool = false) {
        let action: (() -> Void)? = offerEmptyTrash ? { [weak self] in self?.requestEmptyTrash() } : nil
        let message = ToastMessage(
            text: text,
            actionTitle: action == nil ? nil : L("清空废纸篓"),
            action: action
        )
        toast = message
        // 带操作的提示停留更久，便于用户点按
        let duration: TimeInterval = action == nil ? 3 : 8
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            if self?.toast?.id == message.id { self?.toast = nil }
        }
    }

    /// 请求清空废纸篓：先收起提示，统计完成后再弹出确认框或权限引导
    func requestEmptyTrash() {
        toast = nil
        Task.detached(priority: .userInitiated) {
            let snapshot = TrashService.snapshot()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.trash = snapshot
                self.presentTrashPrompt(snapshot)
            }
        }
    }

    /// 用 AppKit 原生弹窗确认，避免 SwiftUI 顶层 alert 抢占子页面的确认框
    @MainActor
    private func presentTrashPrompt(_ snapshot: TrashService.Snapshot) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        if snapshot.accessible {
            alert.alertStyle = .warning
            alert.messageText = L("清空废纸篓？")
            alert.informativeText = snapshot.isEmpty
                ? L("将永久删除废纸篓中的所有项目，此操作无法恢复。")
                : L("将永久删除废纸篓中的 {0} 项（约 {1}），清空后无法恢复。", [
                    String(describing: (snapshot.count)),
                    String(describing: (Format.bytes(snapshot.size)))
                ])
            let confirm = alert.addButton(withTitle: L("清空废纸篓"))
            confirm.hasDestructiveAction = true
            alert.addButton(withTitle: L("取消"))
            if alert.runModal() == .alertFirstButtonReturn {
                Task { await self.emptyTrash() }
            }
        } else {
            alert.alertStyle = .informational
            alert.messageText = L("需要完全磁盘访问权限")
            alert.informativeText = L("清空废纸篓需要完全磁盘访问权限，请在系统设置中授权后重试。")
            alert.addButton(withTitle: L("去授权"))
            alert.addButton(withTitle: L("取消"))
            if alert.runModal() == .alertFirstButtonReturn {
                FullDiskAccess.openSettings()
            }
        }
    }

    /// 确认后执行清空，记录活动并刷新磁盘与废纸篓状态
    @MainActor
    func emptyTrash() async {
        let snapshot = await Task.detached(priority: .userInitiated) { TrashService.snapshot() }.value
        guard snapshot.accessible else {
            showToast(L("清空废纸篓需要完全磁盘访问权限，请先授权后重试"))
            return
        }
        let report = await TrashService.empty()
        if !report.removed.isEmpty {
            HistoryStore.shared.append(ActivityRecord(
                kind: .cleanup,
                title: L("清空废纸篓"),
                detail: L("永久删除 {0} 项，失败 {1} 项", [
                    String(describing: (report.removedCount)),
                    String(describing: (report.failures.count))
                ]),
                freed: report.freed,
                itemCount: report.removedCount
            ))
        }
        refreshDisk()
        refreshTrash()
        if report.removed.isEmpty && report.failures.isEmpty {
            showToast(L("废纸篓已经是空的"))
        } else {
            showToast(L("废纸篓已清空，释放 {0}", [String(describing: (Format.bytes(report.freed)))]))
        }
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// 主窗口关闭后隐藏 Dock 图标，只保留菜单栏状态项；重新打开主窗口时恢复
enum DockVisibility {
    static func showDockIcon() {
        // 静默计划清理模式不需要回到 Dock
        guard !CommandLine.arguments.contains(CleanScheduler.launchArgument) else { return }
        guard NSApp.activationPolicy() != .regular else { return }
        NSApp.setActivationPolicy(.regular)
    }

    static func hideDockIcon() {
        guard !CommandLine.arguments.contains(CleanScheduler.launchArgument) else { return }
        guard NSApp.activationPolicy() != .accessory else { return }
        NSApp.setActivationPolicy(.accessory)
    }
}

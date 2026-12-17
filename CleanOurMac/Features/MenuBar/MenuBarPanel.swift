import SwiftUI
import AppKit

@MainActor
final class MenuBarModel: ObservableObject {
    @Published var cleaning = false
    @Published var phase = ""
    @Published var lastFreed: Int64?
    @Published var lastFailures = 0
    @Published var errorText: String?

    /// 等待用户确认的扫描结果
    @Published var pendingCount = 0
    @Published var pendingSize: Int64 = 0
    @Published var pendingContainsTrash = false
    @Published var hasPendingConfirm = false
    private var pendingPlan: QuickClean.Plan?

    func quickClean(state: AppState) async {
        guard !cleaning else { return }
        cleaning = true
        errorText = nil
        phase = L("正在检查可清理的内容…")

        let plan = await QuickClean.scanPlan { [weak self] progress in
            self?.phase = L("正在扫描 {0}（{1}/{2}）", [String(describing: (progress.currentRule)), String(describing: (progress.completed)), String(describing: (progress.total))])
        }

        if Preferences.shared.confirmBeforeClean, !plan.entries.isEmpty {
            pendingPlan = plan
            pendingCount = plan.entries.count
            pendingSize = plan.totalSize
            pendingContainsTrash = plan.containsTrash
            hasPendingConfirm = true
            phase = ""
            cleaning = false
            return
        }
        await finish(plan, state: state)
    }

    func confirmPending(state: AppState) async {
        guard let plan = pendingPlan else { return }
        pendingPlan = nil
        hasPendingConfirm = false
        await finish(plan, state: state)
    }

    func cancelPending() {
        pendingPlan = nil
        hasPendingConfirm = false
    }

    private func finish(_ plan: QuickClean.Plan, state: AppState) async {
        cleaning = true
        phase = L("正在清理…")
        let outcome = await QuickClean.execute(plan)
        lastFreed = outcome.report.preview ? nil : outcome.report.freed
        lastFailures = outcome.report.failures.count
        phase = ""
        cleaning = false
        state.refreshDisk()

        if outcome.report.preview {
            errorText = outcome.scanned > 0
                ? L("试运行：本可释放 {0}", [String(describing: (Format.bytes(outcome.report.freed)))])
                : L("没有发现可清理的系统垃圾")
        } else if outcome.report.removedCount == 0 {
            errorText = outcome.scanned > 0 ? L("没有可删除的条目，可能需要管理员权限") : L("没有发现可清理的系统垃圾")
        } else if outcome.report.failures.count > 0 {
            errorText = L("{0} 项因权限未能删除", [String(describing: (outcome.report.failures.count))])
        } else {
            errorText = nil
        }
    }
}

/// 菜单栏上的常驻标签：默认只显示应用图标，开启指标后再显示 CPU、内存与网速
struct MenuBarLabel: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject private var monitor = StatusModel.shared

    /// 菜单栏文字：按用户勾选的指标拼接
    private var barText: String {
        let metrics = monitor.metrics
        var parts: [String] = []
        if prefs.menuBarShowsCPU {
            parts.append("CPU \(Int(metrics.cpu * 100))%")
        }
        if prefs.menuBarShowsMemory {
            parts.append(L("内存 {0}%", [String(describing: (Int(metrics.memoryRatio * 100)))]))
        }
        if prefs.menuBarShowsNetwork {
            parts.append("↓\(Format.rate(metrics.downSpeed)) ↑\(Format.rate(metrics.upSpeed))")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 5) {
            // 独立的状态栏品牌符号：单色 Template 图标，随深浅色菜单栏自动反色
            Image("MenuBarIcon")
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
            if prefs.menuBarShowsMetrics, !barText.isEmpty {
                Text(barText)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
        }
    }
}

/// 菜单栏弹出面板：磁盘概况 + 一键快速清理 + 常用入口
struct MenuBarPanel: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject private var monitor = StatusModel.shared
    @StateObject private var model = MenuBarModel()
    @State private var panelWindow: NSWindow?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            VStack(spacing: 10) {
                diskCard
                if prefs.menuBarShowsMetrics,
                   prefs.menuBarShowsCPU || prefs.menuBarShowsMemory || prefs.menuBarShowsNetwork {
                    metricsCard
                }
                cleanCard
            }
            .padding(14)
            Divider().overlay(Theme.stroke)
            actions
        }
        .frame(width: 312)
        .background(Theme.background)
        .background(PanelWindowProbe { window in
            if panelWindow !== window { panelWindow = window }
        })
        .onAppear { state.refreshDisk() }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(nsImage: AppInfo.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text("CleanOurMac")
                    .font(.display(13, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(L("保持在后台，随时清理"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var diskCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(L("磁盘空间"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                Spacer()
                Text("\(Int(state.disk.usedRatio * 100))%")
                    .font(.numeric(11, weight: .semibold))
                    .foregroundStyle(state.disk.usedRatio > 0.85 ? Theme.warn : Theme.accent)
            }
            MeterBar(value: state.disk.usedRatio,
                     gradient: state.disk.usedRatio > 0.85 ? Theme.warmGradient : Theme.accentGradient,
                     height: 6,
                     label: L("磁盘空间"))
            Text(L("剩余 {0} / 共 {1}", [String(describing: (Format.bytes(state.disk.free))), String(describing: (Format.bytes(state.disk.total)))]))
                .font(.system(size: 10))
                .foregroundStyle(Theme.textFaint)
        }
        .card(padding: 12, radius: 12)
    }

    private var metricsCard: some View {
        let metrics = monitor.metrics
        return HStack(spacing: 10) {
            if prefs.menuBarShowsCPU {
                metricColumn(title: "CPU", value: "\(Int(metrics.cpu * 100))%", ratio: metrics.cpu)
            }
            if prefs.menuBarShowsCPU && (prefs.menuBarShowsMemory || prefs.menuBarShowsNetwork) {
                Rectangle().fill(Theme.stroke).frame(width: 1, height: 24)
            }
            if prefs.menuBarShowsMemory {
                metricColumn(title: L("内存"), value: "\(Int(metrics.memoryRatio * 100))%", ratio: metrics.memoryRatio)
            }
            if prefs.menuBarShowsMemory && prefs.menuBarShowsNetwork {
                Rectangle().fill(Theme.stroke).frame(width: 1, height: 24)
            }
            if prefs.menuBarShowsNetwork {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("网络"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textFaint)
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Theme.accent)
                        Text(Format.rate(metrics.downSpeed))
                            .font(.numeric(9.5, weight: .medium))
                            .foregroundStyle(Theme.textDim)
                        Image(systemName: "arrow.up")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Theme.secondary)
                        Text(Format.rate(metrics.upSpeed))
                            .font(.numeric(9.5, weight: .medium))
                            .foregroundStyle(Theme.textDim)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .card(padding: 11, radius: 12)
    }

    private func metricColumn(title: String, value: String, ratio: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 9.5))
                .foregroundStyle(Theme.textFaint)
            Text(value)
                .font(.numeric(11, weight: .semibold))
                .foregroundStyle(ratio > 0.85 ? Theme.warn : Theme.text)
        }
    }

    private var cleanCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.accent)
                Text(L("快速清理"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                if let freed = model.lastFreed, freed > 0 {
                    Text(L("上次释放 {0}", [String(describing: (Format.bytes(freed)))]))
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textFaint)
                }
            }

            Text(L("只清理安全项：缓存、日志、废纸篓与开发缓存"))
                .font(.system(size: 10))
                .foregroundStyle(Theme.textFaint)

            if model.cleaning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.phase)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textDim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if model.hasPendingConfirm {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("将清理 {0} 项，约 {1}。", [String(describing: (model.pendingCount)), String(describing: (Format.bytes(model.pendingSize)))]))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                    if model.pendingContainsTrash {
                        Text(L("其中的废纸篓内容会被永久删除，无法恢复。"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(Theme.warn)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Button {
                            Task { await model.confirmPending(state: state) }
                        } label: {
                            Label(L("确认清理"), systemImage: "wand.and.stars")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PrimaryButtonStyle(compact: true))
                        Button {
                            model.cancelPending()
                        } label: {
                            Text(L("取消"))
                        }
                        .buttonStyle(GhostButtonStyle(compact: true))
                    }
                }
            } else {
                Button {
                    Task { await model.quickClean(state: state) }
                } label: {
                    Label(L("一键清理"), systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))
            }

            if let error = model.errorText {
                Text(error)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card(padding: 12, radius: 12)
    }

    private var actions: some View {
        VStack(spacing: 1) {
            PanelActionRow(icon: "macwindow", title: L("打开主界面")) {
                openMainWindow()
            }

            PanelActionRow(icon: "power", title: L("退出 CleanOurMac")) {
                quitApp()
            }
        }
        .padding(.vertical, 6)
    }

    private func openMainWindow() {
        // 先收起状态栏面板，再切换到主窗口
        if let window = panelWindow ?? NSApp.keyWindow, !window.styleMask.contains(.titled) {
            window.close()
        }
        DockVisibility.showDockIcon()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func quitApp() {
        NSApp.terminate(nil)
        // 极端情况下系统可能忽略退出请求，兜底确保真正退出
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { exit(EXIT_SUCCESS) }
    }
}

/// 获取状态栏弹出面板所在的 NSWindow，便于点击操作行后收起面板
private struct PanelWindowProbe: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onWindow(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onWindow(nsView.window) }
    }
}

/// 状态栏面板的操作行，带原生菜单风格的 hover 高亮
private struct PanelActionRow: View {
    let icon: String
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovering ? Theme.surface(0.09) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .padding(.horizontal, 6)
    }
}

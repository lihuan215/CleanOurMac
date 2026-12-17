import SwiftUI
import AppKit

/// 菜单栏常驻指标：菜单栏文字与弹出面板共用同一份采样数据
@MainActor
final class MenuBarMetrics: ObservableObject {
    static let shared = MenuBarMetrics()

    @Published private(set) var cpu: Double = 0
    @Published private(set) var memory: Double = 0
    @Published private(set) var netDown: Double = 0
    @Published private(set) var netUp: Double = 0

    private let sampler = SystemSampler()
    private var timer: Timer?

    private init() {}

    /// 菜单栏文字：CPU · 内存 · 实时网速
    var barText: String {
        L("CPU {0}% · 内存 {1}% · ↓{2} ↑{3}", [String(describing: (Int(cpu * 100))), String(describing: (Int(memory * 100))), String(describing: (Format.rate(netDown))), String(describing: (Format.rate(netUp)))])
    }

    /// 跟随偏好开关启停采样，关闭后不后台空转
    func setEnabled(_ enabled: Bool) {
        if enabled {
            guard timer == nil else { return }
            _ = sampler.cpuUsage()   // 预热，第一次差值本身没有意义
            _ = sampler.networkSpeed()
            tick()
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        cpu = sampler.cpuUsage()
        memory = sampler.memoryUsage().ratio
        let speed = sampler.networkSpeed()
        netDown = speed.down
        netUp = speed.up
    }
}

@MainActor
final class MenuBarModel: ObservableObject {
    @Published var cleaning = false
    @Published var phase = ""
    @Published var lastFreed: Int64?
    @Published var lastFailures = 0
    @Published var errorText: String?

    func quickClean(state: AppState) async {
        guard !cleaning else { return }
        cleaning = true
        errorText = nil
        phase = L("正在检查可清理的内容…")

        let outcome = await QuickClean.run { [weak self] progress in
            self?.phase = L("正在扫描 {0}（{1}/{2}）", [String(describing: (progress.currentRule)), String(describing: (progress.completed)), String(describing: (progress.total))])
        }

        lastFreed = outcome.report.preview ? nil : outcome.report.freed
        lastFailures = outcome.report.failures.count
        phase = ""
        cleaning = false
        state.refreshDisk()

        if outcome.report.removedCount == 0 {
            errorText = outcome.scanned > 0 ? L("没有可删除的条目，可能需要管理员权限") : L("没有发现可清理的系统垃圾")
        } else if outcome.report.failures.count > 0 {
            errorText = L("{0} 项因权限未能删除", [String(describing: (outcome.report.failures.count))])
        }
    }
}

/// 菜单栏上的常驻标签：默认只显示应用图标，开启指标后再显示 CPU、内存与网速
struct MenuBarLabel: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject private var metrics = MenuBarMetrics.shared

    var body: some View {
        HStack(spacing: 5) {
            // 独立的状态栏品牌符号：单色 Template 图标，随深浅色菜单栏自动反色
            Image("MenuBarIcon")
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
            if prefs.menuBarShowsMetrics {
                Text(metrics.barText)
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
    @ObservedObject private var metrics = MenuBarMetrics.shared
    @StateObject private var model = MenuBarModel()
    @State private var panelWindow: NSWindow?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            VStack(spacing: 10) {
                diskCard
                if prefs.menuBarShowsMetrics {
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
        HStack(spacing: 10) {
            metricColumn(title: "CPU", value: "\(Int(metrics.cpu * 100))%", ratio: metrics.cpu)
            Rectangle().fill(Theme.stroke).frame(width: 1, height: 24)
            metricColumn(title: L("内存"), value: "\(Int(metrics.memory * 100))%", ratio: metrics.memory)
            Rectangle().fill(Theme.stroke).frame(width: 1, height: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("网络"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textFaint)
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Theme.accent)
                    Text(Format.rate(metrics.netDown))
                        .font(.numeric(9.5, weight: .medium))
                        .foregroundStyle(Theme.textDim)
                    Image(systemName: "arrow.up")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Theme.secondary)
                    Text(Format.rate(metrics.netUp))
                        .font(.numeric(9.5, weight: .medium))
                        .foregroundStyle(Theme.textDim)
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

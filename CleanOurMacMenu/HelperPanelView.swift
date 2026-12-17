import SwiftUI
import AppKit

/// CleanMyMac 风格的完整菜单栏监控面板
struct HelperPanelView: View {
    @ObservedObject private var model = HelperMonitorModel.shared
    @State private var expanded: HelperSection?
    @State private var healthExpanded = false
    @State private var contentHeight: CGFloat = 0
    @State private var panelWindow: NSWindow?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(HelperTheme.stroke)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    healthCard
                    monitorList
                    if let recommendation = model.recommendations.first {
                        recommendationCard(recommendation)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(
                    GeometryReader { geometry in
                        Color.clear.preference(key: HelperContentHeightKey.self, value: geometry.size.height)
                    }
                )
            }
            .frame(height: min(max(contentHeight, 120), 520))
            .onPreferenceChange(HelperContentHeightKey.self) { contentHeight = $0 }
            Divider().overlay(HelperTheme.stroke)
            footer
        }
        .frame(width: 352)
        .background(HelperTheme.background)
        .preferredColorScheme(.dark)
        .background(PanelWindowProbe { window in
            if panelWindow !== window { panelWindow = window }
        })
        .overlay(alignment: .bottom) { toastView }
        .animation(.easeInOut(duration: 0.2), value: model.toastMessage)
        .onAppear { model.setPanelVisible(true) }
        .onDisappear { model.setPanelVisible(false) }
    }

    // MARK: - 头部

    /// 面板头部使用应用自身图标，与主界面保持同一品牌标识
    private var brandIcon: NSImage {
        if let path = Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
           let image = NSImage(contentsOfFile: path) {
            return image
        }
        return NSApp.applicationIconImage
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: brandIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
                .shadow(color: Color(red: 0.76, green: 0.23, blue: 1.0).opacity(0.45), radius: 8, y: 2)

            VStack(alignment: .leading, spacing: 1) {
                Text("CleanOurMac")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(HelperTheme.text)
                Text(L("懂清理，更懂你的 Mac"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(HelperTheme.textFaint)
            }
            Spacer()
            if model.speedTesting {
                ProgressView().controlSize(.mini)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: - 健康度

    private var healthCard: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { healthExpanded.toggle() }
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .stroke(HelperTheme.progressTrack, lineWidth: 5)
                        Circle()
                            .trim(from: 0, to: CGFloat(model.health.score) / 100)
                            .stroke(
                                LinearGradient(colors: [healthColor, healthColor.opacity(0.65)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                style: StrokeStyle(lineWidth: 5, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                        Text("\(model.health.score)")
                            .font(.system(size: 15, weight: .bold).monospacedDigit())
                            .foregroundStyle(HelperTheme.text)
                    }
                    .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("Mac 健康度"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(HelperTheme.textFaint)
                        HStack(spacing: 6) {
                            Text(model.health.tier.title)
                                .font(.system(size: 14.5, weight: .bold))
                                .foregroundStyle(HelperTheme.text)
                            Text(L("满分 100"))
                                .font(.system(size: 9))
                                .foregroundStyle(HelperTheme.textFaint)
                        }
                        if !model.health.summary.isEmpty {
                            Text(model.health.summary)
                                .font(.system(size: 9.5))
                                .foregroundStyle(HelperTheme.textDim)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(HelperTheme.textFaint)
                        .rotationEffect(.degrees(healthExpanded ? 180 : 0))
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if healthExpanded {
                VStack(alignment: .leading, spacing: 7) {
                    Divider().overlay(HelperTheme.stroke)
                    ForEach(model.health.factors) { factor in
                        HStack(alignment: .top, spacing: 8) {
                            Circle()
                                .fill(factorColor(factor.status))
                                .frame(width: 6, height: 6)
                                .padding(.top, 4)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(factor.title)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(HelperTheme.text)
                                Text(factor.detail)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(HelperTheme.textFaint)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 11)
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(HelperTheme.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HelperTheme.stroke, lineWidth: 1))
    }

    private var healthColor: Color {
        switch model.health.tier {
        case .excellent, .good: return HelperTheme.green
        case .fair: return HelperTheme.accent
        case .attention: return HelperTheme.orange
        case .critical: return HelperTheme.red
        }
    }

    private func factorColor(_ status: HelperFactorStatus) -> Color {
        switch status {
        case .good: return HelperTheme.green
        case .warning: return HelperTheme.orange
        case .critical: return HelperTheme.red
        }
    }

    // MARK: - 监控器列表

    private var monitorList: some View {
        VStack(spacing: 0) {
            protectionRow
            rowDivider
            storageRow
            rowDivider
            memoryRow
            rowDivider
            batteryRow
            rowDivider
            cpuRow
            rowDivider
            networkRow
            rowDivider
            devicesRow
        }
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(HelperTheme.card.opacity(0.8)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HelperTheme.stroke, lineWidth: 1))
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(HelperTheme.stroke.opacity(0.6))
            .frame(height: 1)
            .padding(.horizontal, 11)
    }

    private var protectionRow: some View {
        monitorRow(
            .protection,
            symbol: "checkmark.shield",
            tint: HelperTheme.green,
            title: L("防护状态"),
            summary: protectionSummary,
            trailing: protectionTrailing.text,
            trailingColor: protectionTrailing.tone
        ) {
            HelperProtectionDetail(protection: model.protection)
        }
    }

    private var protectionSummary: String {
        let xprotect = model.protection.xprotectVersion.map { "XProtect \($0)" } ?? L("XProtect 不可用")
        let fda: String
        switch model.protection.fullDiskAccessGranted {
        case .some(true): fda = L("完全磁盘访问已授权")
        case .some(false): fda = L("完全磁盘访问未授权")
        case .none: fda = L("完全磁盘访问未知")
        }
        return "\(xprotect) · \(fda)"
    }

    private var protectionTrailing: (text: String, tone: Color) {
        switch model.protection.fullDiskAccessGranted {
        case .some(true): return (L("正常"), HelperTheme.green)
        case .some(false): return (L("需授权"), HelperTheme.orange)
        case .none: return ("—", HelperTheme.textFaint)
        }
    }

    private var storageRow: some View {
        let freeTone: Color = model.disk.freeRatio < 0.10 ? HelperTheme.orange : HelperTheme.accent
        return monitorRow(
            .storage,
            symbol: "internaldrive",
            tint: HelperTheme.blue,
            title: L("存储"),
            summary: L("{0} · 剩余 {1}", [
                model.disk.volumeName,
                HelperFormat.bytes(model.disk.free)
            ]),
            trailing: HelperFormat.percent(model.disk.usedRatio),
            trailingColor: freeTone
        ) {
            HelperStorageDetail(
                disk: model.disk,
                onEmptyTrash: { model.requestEmptyTrash() },
                onOpenMain: { openMainApp() }
            )
        }
    }

    private var memoryRow: some View {
        let tone: Color
        switch model.memory.pressure {
        case .normal: tone = HelperTheme.green
        case .warning: tone = HelperTheme.orange
        case .critical: tone = HelperTheme.red
        case .unknown: tone = HelperTheme.textDim
        }
        return monitorRow(
            .memory,
            symbol: "memorychip",
            tint: HelperTheme.accent,
            title: L("内存"),
            summary: L("已用 {0} · 压力 {1}", [
                HelperFormat.percent(model.memory.usageRatio),
                model.memory.pressure.title
            ]),
            trailing: HelperFormat.percent(model.memory.usageRatio),
            trailingColor: tone
        ) {
            HelperMemoryDetail(
                memory: model.memory,
                apps: model.appsByMemory,
                purging: model.purging,
                onFreeMemory: { Task { await model.freeMemory() } },
                onQuit: { model.quitApp($0) }
            )
        }
    }

    private var batteryRow: some View {
        monitorRow(
            .battery,
            symbol: "battery.75",
            tint: HelperTheme.green,
            title: L("电池"),
            summary: batterySummary,
            trailing: model.battery.present ? HelperFormat.percent(model.battery.level) : nil,
            trailingColor: model.battery.present && model.battery.level <= 0.2 && !model.battery.charging
                ? HelperTheme.red : HelperTheme.green
        ) {
            HelperBatteryDetail(
                battery: model.battery,
                apps: model.appsByPower,
                onQuit: { model.quitApp($0) }
            )
            .task {
                model.refreshEnergyUsage()
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: 15_000_000_000)
                    } catch {
                        break
                    }
                    model.refreshEnergyUsage(force: true)
                }
            }
        }
    }

    private var batterySummary: String {
        let battery = model.battery
        guard battery.present else { return L("台式机或未检测到电池") }
        if battery.charging {
            if let minutes = battery.timeToFullMinutes {
                return L("正在充电 · 约 {0} 充满", [HelperFormat.minutes(minutes)])
            }
            return L("正在充电")
        }
        if battery.onAC {
            return battery.fullyCharged ? L("已充满") : L("已接通电源")
        }
        if let minutes = battery.timeRemainingMinutes {
            return L("使用电池 · 约 {0} 可用", [HelperFormat.minutes(minutes)])
        }
        return L("使用电池")
    }

    private var cpuRow: some View {
        let tone: Color = model.cpu.usage > 0.85 ? HelperTheme.orange : HelperTheme.accent
        return monitorRow(
            .cpu,
            symbol: "cpu",
            tint: HelperTheme.orange,
            title: "CPU",
            summary: cpuSummary,
            trailing: HelperFormat.percent(model.cpu.usage),
            trailingColor: tone
        ) {
            HelperCPUDetail(
                cpu: model.cpu,
                apps: model.appsByCPU,
                onQuit: { model.quitApp($0) }
            )
        }
    }

    private var cpuSummary: String {
        if let temp = model.cpu.temperature {
            return L("平均 {0} · 最高 {1}", [
                HelperFormat.temperature(temp.average),
                HelperFormat.temperature(temp.hottest)
            ])
        }
        return L("热压力 {0}", [model.cpu.thermal.title])
    }

    private var networkRow: some View {
        monitorRow(
            .network,
            symbol: "wifi",
            tint: HelperTheme.blue,
            title: L("网络"),
            summary: networkSummary,
            trailing: "↓ \(HelperFormat.rate(model.network.download))",
            trailingColor: HelperTheme.textDim
        ) {
            HelperNetworkDetail(
                network: model.network,
                speedTesting: model.speedTesting,
                speedTestError: model.speedTestError,
                onSpeedTest: { Task { await model.runSpeedTest() } }
            )
        }
    }

    private var networkSummary: String {
        let network = model.network
        let name: String
        if let ssid = network.ssid, !ssid.isEmpty {
            name = ssid
        } else if network.ssidNeedsPermission {
            name = L("Wi-Fi（名称需定位权限）")
        } else if !network.interfaceName.isEmpty {
            name = network.interfaceName
        } else {
            name = L("未连接")
        }
        let security = network.security
        if security.isEmpty {
            return name
        }
        return "\(name) · \(security)"
    }

    private var devicesRow: some View {
        let count = model.devices.volumes.count
            + model.devices.bluetooth.count
            + (model.devices.externalDisplayCount > 0 ? 1 : 0)
        return monitorRow(
            .devices,
            symbol: "externaldrive.connected.to.line.below",
            tint: HelperTheme.accent2,
            title: L("连接设备"),
            summary: devicesSummary,
            trailing: count > 0 ? "\(count)" : nil,
            trailingColor: HelperTheme.textDim
        ) {
            HelperDevicesDetail(devices: model.devices)
        }
    }

    private var devicesSummary: String {
        var parts: [String] = []
        if let volume = model.devices.volumes.first {
            parts.append(volume.name)
        }
        if !model.devices.bluetooth.isEmpty {
            parts.append(L("蓝牙 {0}", [String(describing: model.devices.bluetooth.count)]))
        }
        if model.devices.externalDisplayCount > 0 {
            parts.append(L("显示器 {0}", [String(describing: model.devices.externalDisplayCount)]))
        }
        return parts.isEmpty ? L("未检测到外接设备") : parts.joined(separator: " · ")
    }

    // MARK: - 通用监控器行

    private func monitorRow<Detail: View>(
        _ section: HelperSection,
        symbol: String,
        tint: Color,
        title: String,
        summary: String,
        trailing: String?,
        trailingColor: Color = HelperTheme.textDim,
        @ViewBuilder detail: @escaping () -> Detail
    ) -> some View {
        let isExpanded = expanded == section
        return VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    expanded = isExpanded ? nil : section
                }
            } label: {
                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(tint.opacity(0.20))
                        Image(systemName: symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                    .frame(width: 26, height: 26)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(HelperTheme.text)
                            .lineLimit(1)
                        Text(summary)
                            .font(.system(size: 9.5))
                            .foregroundStyle(HelperTheme.textFaint)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 6)
                    if let trailing {
                        Text(trailing)
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(trailingColor)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(HelperTheme.textFaint)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .padding(.leading, 3)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(isExpanded ? HelperTheme.cardStrong.opacity(0.6) : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                detail()
                    .padding(.horizontal, 11)
                    .padding(.top, 2)
                    .padding(.bottom, 11)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - 建议卡片

    private func recommendationCard(_ recommendation: HelperRecommendation) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: recommendation.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HelperTheme.accent)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(recommendation.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(HelperTheme.text)
                Text(recommendation.detail)
                    .font(.system(size: 9.5))
                    .foregroundStyle(HelperTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle = recommendation.actionTitle, let action = recommendation.action {
                    Button(actionTitle) {
                        perform(action)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HelperTheme.accent)
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 4)
            Button {
                model.dismissRecommendation(recommendation.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(HelperTheme.textFaint)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("30 天内不再提示"))
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(HelperTheme.accent.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HelperTheme.accent.opacity(0.24), lineWidth: 1))
    }

    private func perform(_ action: HelperRecommendation.Action) {
        switch action {
        case .emptyTrash:
            model.requestEmptyTrash()
        case .freeMemory:
            Task { await model.freeMemory() }
        case .openMain:
            openMainApp()
        }
    }

    // MARK: - 底部操作

    private var footer: some View {
        VStack(spacing: 1) {
            PanelActionRow(icon: "macwindow", title: L("打开主界面")) {
                openMainApp()
            }
            PanelActionRow(icon: "gearshape", title: L("设置…")) {
                openSettings()
            }
            PanelActionRow(icon: "power", title: L("退出 CleanOurMac")) {
                quitHelper()
            }
        }
        .padding(.vertical, 5)
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast = model.toastMessage {
            Text(toast)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(HelperTheme.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.black.opacity(0.62)))
                .overlay(Capsule().strokeBorder(HelperTheme.stroke, lineWidth: 1))
                .padding(.bottom, 104)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    // MARK: - 窗口与进程操作

    private var mainAppURL: URL? {
        // .../CleanOurMac.app/Contents/Library/LoginItems/CleanOurMacMenu.app
        let embedded = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: embedded.path) { return embedded }
        let installed = URL(fileURLWithPath: "/Applications/CleanOurMac.app")
        return FileManager.default.fileExists(atPath: installed.path) ? installed : nil
    }

    private func closePanel() {
        if let window = panelWindow ?? NSApp.keyWindow, !window.styleMask.contains(.titled) {
            window.close()
        }
    }

    private func openMainApp() {
        closePanel()
        guard let url = mainAppURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in }
    }

    private func openSettings() {
        closePanel()
        MenuBarShared.requestOpenSettings()
        guard let url = mainAppURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            // 主程序已在运行时通过分布式通知立刻打开设置；首次启动则由主程序消费请求标记
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                DistributedNotificationCenter.default().post(
                    name: Notification.Name("com.cleanourmac.showSettings"),
                    object: nil
                )
            }
        }
    }

    private func quitHelper() {
        MenuBarShared.setUserQuit(true)
        // 状态栏面板退出时一并退出主面板，避免只关掉菜单栏留下主窗口
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.cleanourmac.app") {
            app.terminate()
        }
        NSApp.terminate(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { exit(EXIT_SUCCESS) }
    }
}

private struct HelperContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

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
                    .foregroundStyle(hovering ? HelperTheme.text : HelperTheme.textDim)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(HelperTheme.text)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovering ? HelperTheme.cardStrong : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .padding(.horizontal, 6)
    }
}

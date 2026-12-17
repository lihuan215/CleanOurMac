import SwiftUI
import AppKit

// MARK: - 通用组件

struct HelperProgressBar: View {
    let value: Double
    var tint: Color = HelperTheme.accent
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(HelperTheme.progressTrack)
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.85), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(height, geometry.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: height)
    }
}

struct HelperSparkline: View {
    let values: [Double]
    var tint: Color = HelperTheme.accent

    var body: some View {
        GeometryReader { geometry in
            if values.count >= 2, let maxValue = values.max(), maxValue > 0 {
                let width = geometry.size.width
                let height = geometry.size.height
                let step = width / CGFloat(values.count - 1)
                let points = values.enumerated().map { index, value in
                    CGPoint(x: CGFloat(index) * step,
                            y: height - CGFloat(value / maxValue) * (height - 2) - 1)
                }
                ZStack {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: height))
                        for point in points { path.addLine(to: point) }
                        path.addLine(to: CGPoint(x: width, y: height))
                        path.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [tint.opacity(0.28), tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))

                    Path { path in
                        path.move(to: points[0])
                        for point in points.dropFirst() { path.addLine(to: point) }
                    }
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
            } else {
                Capsule().fill(HelperTheme.progressTrack.opacity(0.6))
            }
        }
    }
}

struct HelperPillButton: View {
    let title: String
    var symbol: String?
    var tint: Color = HelperTheme.accent
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
                }
                Text(title).font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(disabled ? HelperTheme.textFaint : tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(Capsule().fill(tint.opacity(disabled ? 0.06 : 0.16)))
            .overlay(Capsule().strokeBorder(tint.opacity(disabled ? 0.10 : 0.28), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

struct HelperStatusBadge: View {
    let title: String
    let tone: Color

    var body: some View {
        Text(title)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(tone)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tone.opacity(0.16)))
    }
}

struct HelperMetricColumn: View {
    let title: String
    let value: String
    var tone: Color = HelperTheme.text

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(HelperTheme.textFaint)
            Text(value)
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(tone)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct HelperDetailRow: View {
    let title: String
    let value: String
    var valueTone: Color = HelperTheme.textDim

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(HelperTheme.textDim)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(valueTone)
                .lineLimit(1)
        }
    }
}

// MARK: - 应用占用列表

struct HelperAppUsageList: View {
    enum Metric {
        case cpu
        case memory
        case power
    }

    let title: String
    let apps: [HelperAppUsage]
    let metric: Metric
    var totalMemory: Int64 = 0
    let onQuit: (HelperAppUsage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(HelperTheme.textFaint)
            if apps.isEmpty {
                Text(L("暂无数据"))
                    .font(.system(size: 10))
                    .foregroundStyle(HelperTheme.textFaint)
            } else {
                VStack(spacing: 1) {
                    ForEach(apps) { app in
                        HStack(spacing: 8) {
                            Text(app.name)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(HelperTheme.text)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Text(valueText(app))
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(tone(app))
                            Button(L("退出")) {
                                onQuit(app)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(HelperTheme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(HelperTheme.accent.opacity(0.14)))
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func valueText(_ app: HelperAppUsage) -> String {
        switch metric {
        case .cpu:
            return String(format: "%.1f%%", app.cpu)
        case .memory:
            return HelperFormat.bytes(app.memory)
        case .power:
            return String(format: "%.1f", app.power)
        }
    }

    private func tone(_ app: HelperAppUsage) -> Color {
        switch metric {
        case .cpu:
            return app.cpu > 20 ? HelperTheme.orange : HelperTheme.accent
        case .memory:
            if totalMemory > 0, Double(app.memory) / Double(totalMemory) > 0.2 {
                return HelperTheme.orange
            }
            return HelperTheme.accent
        case .power:
            return app.power > 5 ? HelperTheme.orange : HelperTheme.accent
        }
    }
}

// MARK: - 防护状态

struct HelperProtectionDetail: View {
    let protection: HelperProtectionSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HelperDetailRow(
                title: L("系统防护（XProtect）"),
                value: protection.xprotectVersion.map { L("定义版本 {0}", [$0]) } ?? L("不可用")
            )
            HelperDetailRow(
                title: L("完全磁盘访问"),
                value: fdaText,
                valueTone: fdaTone
            )
            Text(L("展示 macOS 自带的 XProtect 防护状态，不提供实时杀毒引擎。"))
                .font(.system(size: 9))
                .foregroundStyle(HelperTheme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
            if protection.fullDiskAccessGranted == false {
                HelperPillButton(title: L("去授权"), symbol: "lock.shield") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }

    private var fdaText: String {
        switch protection.fullDiskAccessGranted {
        case .some(true): return L("已授权")
        case .some(false): return L("未授权")
        case .none: return L("无法判断")
        }
    }

    private var fdaTone: Color {
        switch protection.fullDiskAccessGranted {
        case .some(true): return HelperTheme.green
        case .some(false): return HelperTheme.orange
        case .none: return HelperTheme.textFaint
        }
    }
}

// MARK: - 存储

struct HelperStorageDetail: View {
    let disk: HelperDiskSnapshot
    let onEmptyTrash: () -> Void
    let onOpenMain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L("启动磁盘"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(HelperTheme.textFaint)
                    Spacer()
                    Text(L("已用 {0} · 剩余 {1}", [
                        HelperFormat.bytes(disk.total - disk.free),
                        HelperFormat.bytes(disk.free)
                    ]))
                        .font(.system(size: 10))
                        .foregroundStyle(HelperTheme.textDim)
                }
                HelperProgressBar(value: disk.usedRatio, tint: disk.freeRatio < 0.10 ? HelperTheme.orange : HelperTheme.accent, height: 6)
            }

            HStack(spacing: 8) {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HelperTheme.blue)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("废纸篓"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HelperTheme.text)
                    Text(trashDetail)
                        .font(.system(size: 9.5))
                        .foregroundStyle(HelperTheme.textFaint)
                }
                Spacer(minLength: 6)
                if disk.trashAccessible, disk.trashCount > 0 {
                    HelperPillButton(title: L("清空"), symbol: "trash.fill", tint: HelperTheme.orange, action: onEmptyTrash)
                }
            }

            Divider().overlay(HelperTheme.stroke)

            if let health = disk.health {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(L("磁盘健康"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(HelperTheme.textFaint)
                        HelperStatusBadge(title: health.status.title, tone: healthTone(health.status))
                        Spacer()
                        Text(L("剩余寿命 {0}%", [String(describing: health.remainingLife)]))
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(healthTone(health.status))
                    }
                    HStack(spacing: 16) {
                        HelperMetricColumn(title: L("磁盘温度"), value: health.temperatureC.map { HelperFormat.temperature($0) } ?? L("不可用"))
                        HelperMetricColumn(title: L("已用寿命"), value: "\(health.percentageUsed)%")
                        HelperMetricColumn(title: L("备用块"), value: "\(health.availableSpare)%")
                    }
                    Text(L("{0} · 已写入 {1} · 通电 {2} 小时", [
                        health.model,
                        HelperFormat.bytes(health.bytesWritten),
                        String(describing: health.powerOnHours)
                    ]))
                        .font(.system(size: 9))
                        .foregroundStyle(HelperTheme.textFaint)
                        .lineLimit(1)
                }
            } else {
                Text(L("当前启动磁盘不提供 NVMe SMART 数据（仅 Apple 内置 NVMe SSD 支持）"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(HelperTheme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HelperPillButton(title: L("打开空间分析"), symbol: "square.grid.3x3", tint: HelperTheme.blue, action: onOpenMain)
        }
    }

    private var trashDetail: String {
        guard disk.trashAccessible else { return L("需要完全磁盘访问权限") }
        if disk.trashCount == 0 { return L("废纸篓已经是空的") }
        return L("{0} 项 · 约 {1}", [String(describing: disk.trashCount), HelperFormat.bytes(disk.trashSize)])
    }

    private func healthTone(_ status: DiskHealthInfo.Status) -> Color {
        switch status {
        case .normal: return HelperTheme.green
        case .warning: return HelperTheme.orange
        case .critical: return HelperTheme.red
        }
    }
}

// MARK: - 内存

struct HelperMemoryDetail: View {
    let memory: HelperMemorySnapshot
    let apps: [HelperAppUsage]
    let purging: Bool
    let onFreeMemory: () -> Void
    let onQuit: (HelperAppUsage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(HelperFormat.percent(memory.usageRatio))
                    .font(.system(size: 20, weight: .bold).monospacedDigit())
                    .foregroundStyle(HelperTheme.text)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("已用 {0} / 共 {1}", [
                        HelperFormat.bytes(memory.used),
                        HelperFormat.bytes(memory.total)
                    ]))
                        .font(.system(size: 10))
                        .foregroundStyle(HelperTheme.textDim)
                    HStack(spacing: 5) {
                        HelperStatusBadge(title: L("压力 {0}", [memory.pressure.title]), tone: pressureTone)
                        if memory.pressure == .critical || memory.pressure == .warning {
                            Text(L("建议释放可回收内存"))
                                .font(.system(size: 9))
                                .foregroundStyle(HelperTheme.orange)
                        }
                    }
                }
                Spacer(minLength: 4)
                HelperPillButton(
                    title: purging ? L("释放中…") : L("释放内存"),
                    symbol: "memorychip",
                    disabled: purging,
                    action: onFreeMemory
                )
            }

            allocationBar

            HStack(spacing: 14) {
                HelperMetricColumn(title: L("交换空间"), value: HelperFormat.bytes(memory.swapUsed))
                HelperMetricColumn(title: L("压缩内存"), value: HelperFormat.bytes(memory.compressed))
                HelperMetricColumn(title: L("可用内存"), value: HelperFormat.bytes(memory.availableBytes))
            }

            Divider().overlay(HelperTheme.stroke)

            HelperAppUsageList(
                title: L("内存占用 Top 应用"),
                apps: apps,
                metric: .memory,
                totalMemory: memory.total,
                onQuit: onQuit
            )
        }
    }

    private var allocationBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geometry in
                HStack(spacing: 1) {
                    let total = max(1, Double(memory.total))
                    Rectangle()
                        .fill(HelperTheme.blue)
                        .frame(width: max(0, geometry.size.width * Double(memory.systemBytes) / total))
                    Rectangle()
                        .fill(HelperTheme.accent)
                        .frame(width: max(0, geometry.size.width * Double(memory.appBytes) / total))
                    Rectangle()
                        .fill(HelperTheme.progressTrack)
                }
                .clipShape(Capsule())
            }
            .frame(height: 7)

            HStack(spacing: 12) {
                legend(color: HelperTheme.blue, title: L("系统"), value: memory.systemBytes)
                legend(color: HelperTheme.accent, title: L("应用"), value: memory.appBytes)
                legend(color: HelperTheme.textFaint, title: L("可用"), value: memory.availableBytes)
            }
        }
    }

    private func legend(color: Color, title: String, value: Int64) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(HelperTheme.textFaint)
            Text(HelperFormat.bytes(value))
                .font(.system(size: 9, weight: .medium).monospacedDigit())
                .foregroundStyle(HelperTheme.textDim)
        }
    }

    private var pressureTone: Color {
        switch memory.pressure {
        case .normal: return HelperTheme.green
        case .warning: return HelperTheme.orange
        case .critical: return HelperTheme.red
        case .unknown: return HelperTheme.textFaint
        }
    }
}

// MARK: - 电池

struct HelperBatteryDetail: View {
    let battery: HelperBatterySnapshot
    let apps: [HelperAppUsage]
    let onQuit: (HelperAppUsage) -> Void

    var body: some View {
        if !battery.present {
            Text(L("台式机或未检测到电池"))
                .font(.system(size: 10.5))
                .foregroundStyle(HelperTheme.textFaint)
        } else {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    Image(systemName: batterySymbol)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(batteryTone)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(HelperFormat.percent(battery.level))
                            .font(.system(size: 18, weight: .bold).monospacedDigit())
                            .foregroundStyle(HelperTheme.text)
                        Text(stateLine)
                            .font(.system(size: 10))
                            .foregroundStyle(HelperTheme.textDim)
                    }
                    Spacer()
                }

                segmentedBar

                HStack(spacing: 14) {
                    if let health = battery.health {
                        HelperMetricColumn(
                            title: L("健康度"),
                            value: HelperFormat.percent(health),
                            tone: health < 0.8 ? HelperTheme.orange : HelperTheme.green
                        )
                    }
                    HelperMetricColumn(
                        title: L("循环次数"),
                        value: battery.cycles.map { L("{0} / 1000", [String(describing: $0)]) } ?? L("不可用")
                    )
                    HelperMetricColumn(
                        title: L("电池温度"),
                        value: battery.temperatureC.map { HelperFormat.temperature($0) } ?? L("不可用")
                    )
                }

                if !apps.isEmpty {
                    Divider().overlay(HelperTheme.stroke)
                    HelperAppUsageList(
                        title: L("高耗电应用"),
                        apps: apps,
                        metric: .power,
                        onQuit: onQuit
                    )
                }
            }
        }
    }

    private var segmentedBar: some View {
        GeometryReader { geometry in
            let segments = 10
            let filled = Int((battery.level * Double(segments)).rounded())
            let spacing: CGFloat = 2
            let width = (geometry.size.width - CGFloat(segments - 1) * spacing) / CGFloat(segments)
            HStack(spacing: spacing) {
                ForEach(0..<segments, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(index < filled ? batteryTone : HelperTheme.progressTrack)
                        .frame(width: width, height: 8)
                }
            }
        }
        .frame(height: 8)
    }

    private var batterySymbol: String {
        if battery.charging || battery.onAC { return "battery.100.bolt" }
        if battery.level <= 0.2 { return "battery.25" }
        if battery.level <= 0.5 { return "battery.50" }
        if battery.level <= 0.75 { return "battery.75" }
        return "battery.100"
    }

    private var batteryTone: Color {
        if battery.charging || battery.onAC { return HelperTheme.green }
        if battery.level <= 0.2 { return HelperTheme.red }
        return HelperTheme.green
    }

    private var stateLine: String {
        var parts: [String] = []
        if battery.charging {
            parts.append(L("正在充电"))
            if let minutes = battery.timeToFullMinutes {
                parts.append(L("约 {0} 充满", [HelperFormat.minutes(minutes)]))
            }
        } else if battery.onAC {
            parts.append(battery.fullyCharged ? L("已充满") : L("已接通电源"))
        } else {
            parts.append(L("使用电池"))
            if let minutes = battery.timeRemainingMinutes {
                parts.append(L("约 {0} 可用", [HelperFormat.minutes(minutes)]))
            }
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - CPU

struct HelperCPUDetail: View {
    let cpu: HelperCPUSnapshot
    let apps: [HelperAppUsage]
    let onQuit: (HelperAppUsage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(HelperFormat.percent(cpu.usage))
                        .font(.system(size: 20, weight: .bold).monospacedDigit())
                        .foregroundStyle(HelperTheme.text)
                    Text(L("实时 CPU 负载"))
                        .font(.system(size: 9))
                        .foregroundStyle(HelperTheme.textFaint)
                }
                HelperSparkline(values: cpu.history, tint: cpuTint)
                    .frame(height: 34)
            }

            HStack(spacing: 14) {
                HelperMetricColumn(
                    title: L("CPU 温度"),
                    value: cpu.temperature.map { String(format: "%.1f°C", $0.average) } ?? L("不可用"),
                    tone: cpuTemperatureTone
                )
                HelperMetricColumn(
                    title: L("最高温度"),
                    value: cpu.temperature.map { String(format: "%.1f°C", $0.hottest) } ?? L("不可用"),
                    tone: cpuTemperatureTone
                )
                HelperMetricColumn(
                    title: L("热压力"),
                    value: cpu.thermal.title,
                    tone: cpu.thermal == .nominal ? HelperTheme.green : HelperTheme.orange
                )
                HelperMetricColumn(
                    title: L("运行时长"),
                    value: HelperFormat.uptime(cpu.uptime)
                )
            }

            Divider().overlay(HelperTheme.stroke)

            HelperAppUsageList(
                title: L("CPU 占用 Top 应用"),
                apps: apps,
                metric: .cpu,
                onQuit: onQuit
            )
        }
    }

    private var cpuTint: Color {
        cpu.usage > 0.85 ? HelperTheme.orange : HelperTheme.accent
    }

    private var cpuTemperatureTone: Color {
        guard let temp = cpu.temperature?.hottest else { return HelperTheme.textDim }
        if temp >= 76 { return HelperTheme.red }
        if temp >= 56 { return HelperTheme.orange }
        return HelperTheme.text
    }
}

// MARK: - 网络

struct HelperNetworkDetail: View {
    let network: HelperNetworkSnapshot
    let speedTesting: Bool
    let speedTestError: String?
    let onSpeedTest: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: network.isWiFi ? "wifi" : "cable.connector")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HelperTheme.blue)
                    Text(networkName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HelperTheme.text)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let vpn = network.vpnName {
                        HelperStatusBadge(title: L("VPN"), tone: HelperTheme.green)
                        Text(vpn)
                            .font(.system(size: 9.5))
                            .foregroundStyle(HelperTheme.textDim)
                            .lineLimit(1)
                    } else if !securityRating.title.isEmpty {
                        HelperStatusBadge(title: securityRating.title, tone: securityRating.tone)
                    }
                }
                HStack(spacing: 10) {
                    if !network.security.isEmpty {
                        Text(L("安全协议：{0}", [network.security]))
                            .font(.system(size: 9.5))
                            .foregroundStyle(HelperTheme.textFaint)
                    }
                    if let since = network.connectedSince {
                        Text(L("已连接 {0}", [HelperFormat.uptime(Date().timeIntervalSince(since))]))
                            .font(.system(size: 9.5))
                            .foregroundStyle(HelperTheme.textFaint)
                    }
                }
            }

            HStack(spacing: 12) {
                speedColumn(title: L("下载"), value: network.download, symbol: "arrow.down", tone: HelperTheme.green)
                speedColumn(title: L("上传"), value: network.upload, symbol: "arrow.up", tone: HelperTheme.blue)
            }
            HelperSparkline(values: network.history, tint: HelperTheme.blue)
                .frame(height: 30)

            HStack(spacing: 8) {
                HelperPillButton(
                    title: speedTesting ? L("正在测速…") : L("开始测速"),
                    symbol: "speedometer",
                    tint: HelperTheme.blue,
                    disabled: speedTesting,
                    action: onSpeedTest
                )
                if speedTesting {
                    ProgressView().controlSize(.mini)
                }
                if let result = network.speedTest {
                    Text(L("下行 {0} Mbps · 上行 {1} Mbps", [
                        String(format: "%.1f", result.downloadMbps),
                        String(format: "%.1f", result.uploadMbps)
                    ]))
                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(HelperTheme.textDim)
                }
            }
            if let error = speedTestError {
                Text(error)
                    .font(.system(size: 9.5))
                    .foregroundStyle(HelperTheme.orange)
            }
        }
    }

    private var networkName: String {
        if let ssid = network.ssid, !ssid.isEmpty { return ssid }
        if network.ssidNeedsPermission { return L("Wi-Fi（名称需定位权限）") }
        if !network.interfaceName.isEmpty { return network.interfaceName }
        return L("未连接")
    }

    private var securityRating: (title: String, tone: Color) {
        if network.vpnName != nil { return (L("安全"), HelperTheme.green) }
        let value = network.security.uppercased()
        if value.contains("WPA3") { return (L("强"), HelperTheme.green) }
        if value.contains("WPA2") { return (L("安全"), HelperTheme.green) }
        if value.contains("WPA") || value.contains("WEP") { return (L("较弱"), HelperTheme.orange) }
        if network.isWiFi && value.isEmpty { return (L("开放网络"), HelperTheme.red) }
        return ("", HelperTheme.textFaint)
    }

    private func speedColumn(title: String, value: Double, symbol: String, tone: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(tone)
                Text(title)
                    .font(.system(size: 9))
                    .foregroundStyle(HelperTheme.textFaint)
            }
            Text(HelperFormat.rate(value))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(HelperTheme.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 连接设备

struct HelperDevicesDetail: View {
    let devices: HelperDevicesSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if devices.volumes.isEmpty && devices.bluetooth.isEmpty && devices.externalDisplayCount == 0 {
                Text(L("未检测到外接设备"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(HelperTheme.textFaint)
            }

            ForEach(devices.volumes) { volume in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "externaldrive")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(HelperTheme.blue)
                        Text(volume.name)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(HelperTheme.text)
                            .lineLimit(1)
                        Spacer()
                        Text(L("剩余 {0}", [HelperFormat.bytes(volume.free)]))
                            .font(.system(size: 9.5))
                            .foregroundStyle(HelperTheme.textDim)
                    }
                    HelperProgressBar(value: volume.usedRatio, tint: HelperTheme.blue, height: 4)
                }
            }

            if devices.externalDisplayCount > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "display")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(HelperTheme.accent2)
                    Text(L("外接显示器"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HelperTheme.text)
                    Spacer()
                    Text(L("{0} 台", [String(describing: devices.externalDisplayCount)]))
                        .font(.system(size: 9.5))
                        .foregroundStyle(HelperTheme.textDim)
                }
            }

            if !devices.bluetooth.isEmpty {
                Divider().overlay(HelperTheme.stroke)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("蓝牙与外设"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(HelperTheme.textFaint)
                    ForEach(devices.bluetooth) { device in
                        HStack(spacing: 6) {
                            Image(systemName: device.connected ? "dot.radiowaves.left.and.right" : "headphones")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(device.connected ? HelperTheme.green : HelperTheme.textFaint)
                                .frame(width: 14)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(device.name)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(HelperTheme.text)
                                    .lineLimit(1)
                                Text(device.connected ? L("已连接") : L("已配对"))
                                    .font(.system(size: 9))
                                    .foregroundStyle(HelperTheme.textFaint)
                            }
                            Spacer(minLength: 6)
                            if !device.batterySummary.isEmpty {
                                Text(device.batterySummary)
                                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(lowBattery(device) ? HelperTheme.red : HelperTheme.textDim)
                            }
                        }
                    }
                }
            }
        }
    }

    private func lowBattery(_ device: HelperBluetoothDevice) -> Bool {
        guard let lowest = device.lowestBattery else { return false }
        return lowest < 20
    }
}

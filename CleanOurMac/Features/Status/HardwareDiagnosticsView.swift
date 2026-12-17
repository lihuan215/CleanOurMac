import SwiftUI

/// 硬件诊断模型：磁盘 SMART 健康、CPU/电池温度、热压力与可回收内存释放
@MainActor
final class HardwareDiagnosticsModel: ObservableObject {
    @Published var snapshot: HardwareSnapshot?
    @Published var loading = false
    @Published var purgeOutcome: MemoryPurgeOutcome?

    func refresh() async {
        guard !loading else { return }
        loading = true
        let result = await Task.detached(priority: .utility) { HardwareMonitor.readSnapshot() }.value
        snapshot = result
        loading = false
    }

    func purge() async {
        let outcome = await Task.detached(priority: .userInitiated) { HardwareMonitor.purgePurgeableMemory() }.value
        purgeOutcome = outcome
    }
}

/// 硬件诊断卡片：验证原生 IOKit 探针（不依赖任何外部工具）
struct HardwareDiagnosticsView: View {
    @StateObject private var model = HardwareDiagnosticsModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("硬件诊断"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.textDim)
                    Text(L("原生读取磁盘健康、温度传感器与可回收内存，不依赖外部工具"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textFaint)
                }
                Spacer()
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label(L("刷新"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(GhostButtonStyle(compact: true))
                .disabled(model.loading)
            }

            diskSection
            Divider().overlay(Theme.stroke)
            temperatureSection
            Divider().overlay(Theme.stroke)
            memorySection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14, radius: 16)
        .task { await model.refresh() }
    }

    @ViewBuilder
    private var diskSection: some View {
        if let disk = model.snapshot?.diskHealth {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(L("磁盘健康"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.textFaint)
                    statusBadge(disk.status.title, tone: tone(for: disk.status))
                    Spacer()
                    Text(L("剩余寿命 {0}%", [String(describing: disk.remainingLife)]))
                        .font(.numeric(11, weight: .semibold))
                        .foregroundStyle(tone(for: disk.status))
                }
                HStack(spacing: 16) {
                    miniMetric(title: L("型号"), value: disk.model)
                    if let temp = disk.temperatureC {
                        miniMetric(title: L("磁盘温度"), value: String(format: "%.1f°C", temp))
                    }
                    miniMetric(title: L("已用寿命"), value: "\(disk.percentageUsed)%")
                    miniMetric(title: L("备用块"), value: "\(disk.availableSpare)%")
                }
                Text(L("已写入 {0} · 通电 {1} 小时 · 介质错误 {2}", [
                    String(describing: Format.bytes(disk.bytesWritten)),
                    String(describing: disk.powerOnHours),
                    String(describing: disk.mediaErrors)
                ]))
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
            }
        } else if model.loading {
            Text(L("正在读取硬件信息…"))
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textFaint)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("磁盘健康"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textFaint)
                Text(L("当前启动磁盘不提供 NVMe SMART 数据（仅 Apple 内置 NVMe SSD 支持）"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
        }
    }

    @ViewBuilder
    private var temperatureSection: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("CPU 温度"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textFaint)
                if let cpu = model.snapshot?.cpuTemperature {
                    Text(String(format: "%.1f°C / 最高 %.1f°C", cpu.average, cpu.hottest))
                        .font(.numeric(12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(L("{0} 个传感器 · 热压力 {1}", [
                        String(describing: cpu.sensorCount),
                        String(describing: model.snapshot?.thermalPressure.title ?? L("未知"))
                    ]))
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textFaint)
                } else {
                    Text(L("不可用"))
                        .font(.numeric(12, weight: .semibold))
                        .foregroundStyle(Theme.textFaint)
                    Text(L("未找到 HID 温度传感器"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                Text(L("电池温度"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textFaint)
                if let battery = model.snapshot?.batteryTemperature {
                    Text(String(format: "%.1f°C", battery))
                        .font(.numeric(12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(L("来自电池管理数据"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textFaint)
                } else {
                    Text(L("不可用"))
                        .font(.numeric(12, weight: .semibold))
                        .foregroundStyle(Theme.textFaint)
                    Text(L("台式机或未检测到电池"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("可回收内存"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.textFaint)
                    Text(L("请求内核丢弃可回收内存，不需要管理员权限"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textFaint)
                }
                Spacer(minLength: 8)
                Button {
                    Task { await model.purge() }
                } label: {
                    Label(L("释放可回收内存"), systemImage: "memorychip")
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }
            if let outcome = model.purgeOutcome {
                Text(outcome.message)
                    .font(.system(size: 9.5))
                    .foregroundStyle(outcome.success ? Theme.accent : Theme.warn)
            }
        }
    }

    private func miniMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(Theme.textFaint)
            Text(value)
                .font(.numeric(10.5, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
        }
    }

    private func statusBadge(_ title: String, tone: Color) -> some View {
        Text(title)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(tone)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tone.opacity(0.16)))
    }

    private func tone(for status: DiskHealthInfo.Status) -> Color {
        switch status {
        case .normal: return Theme.accent
        case .warning: return Theme.warn
        case .critical: return Theme.danger
        }
    }
}

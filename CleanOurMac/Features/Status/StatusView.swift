import SwiftUI
import IOKit.ps
import Darwin

// MARK: - 系统采样

final class SystemSampler {
    private var previousCPU: [(busy: UInt32, total: UInt32)] = []
    private var previousNet: (down: Int64, up: Int64) = (0, 0)
    private var previousNetTime = Date()

    func cpuUsage() -> Double {
        var cpuInfo: processor_info_array_t?
        var numCpuInfo: mach_msg_type_number_t = 0
        var numCPUs: natural_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO,
                                  &numCPUs, &cpuInfo, &numCpuInfo) == KERN_SUCCESS,
              let cpuInfo else { return 0 }
        defer {
            vm_deallocate(mach_task_self_,
                          vm_address_t(bitPattern: cpuInfo),
                          vm_size_t(numCpuInfo) * vm_size_t(MemoryLayout<integer_t>.stride))
        }

        let buffer = UnsafeBufferPointer(start: cpuInfo, count: Int(numCpuInfo))
        let stride = Int(CPU_STATE_MAX)
        var current: [(busy: UInt32, total: UInt32)] = []
        for i in 0..<Int(numCPUs) {
            let base = i * stride
            guard base + stride <= buffer.count else { break }
            let user = UInt32(bitPattern: buffer[base + Int(CPU_STATE_USER)])
            let system = UInt32(bitPattern: buffer[base + Int(CPU_STATE_SYSTEM)])
            let nice = UInt32(bitPattern: buffer[base + Int(CPU_STATE_NICE)])
            let idle = UInt32(bitPattern: buffer[base + Int(CPU_STATE_IDLE)])
            let busy = user &+ system &+ nice
            current.append((busy: busy, total: busy &+ idle))
        }

        let previous = previousCPU
        previousCPU = current
        guard previous.count == current.count, !current.isEmpty else { return 0 }

        var deltaBusy: Double = 0
        var deltaTotal: Double = 0
        for (index, now) in current.enumerated() {
            let old = previous[index]
            // 计数器可能回绕，回绕时忽略这一个采样
            if now.total < old.total { continue }
            deltaBusy += Double(now.busy &- old.busy)
            deltaTotal += Double(now.total &- old.total)
        }
        guard deltaTotal > 0 else { return 0 }
        return min(1, max(0, deltaBusy / deltaTotal))
    }

    func memoryUsage() -> (ratio: Double, used: Int64, total: Int64) {
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0, total) }

        let used = (Int64(stats.active_count)
                    + Int64(stats.wire_count)
                    + Int64(stats.compressor_page_count)) * Int64(pageSize)
        return (total > 0 ? min(1, Double(used) / Double(total)) : 0, used, total)
    }

    /// 内存压缩器占用的物理内存
    func compressedMemory() -> Int64 {
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int64(stats.compressor_page_count) * Int64(pageSize)
    }

    /// 已使用的交换空间（vm.swapusage）
    func swapUsed() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return Int64(usage.xsu_used)
    }

    /// 返回 (下载, 上传) 每秒字节数
    func networkSpeed() -> (down: Double, up: Double) {
        let now = Date()
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (0, 0) }
        defer { freeifaddrs(ifaddr) }

        var down: Int64 = 0
        var up: Int64 = 0
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let ifa = current.pointee
            if let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK), let data = ifa.ifa_data {
                let stats = data.assumingMemoryBound(to: if_data.self).pointee
                down += Int64(stats.ifi_ibytes)
                up += Int64(stats.ifi_obytes)
            }
            pointer = ifa.ifa_next
        }

        let elapsed = max(0.2, now.timeIntervalSince(previousNetTime))
        let deltaDown = max(0, down - previousNet.down)
        let deltaUp = max(0, up - previousNet.up)
        previousNet = (down, up)
        previousNetTime = now
        return (Double(deltaDown) / elapsed, Double(deltaUp) / elapsed)
    }

    func battery() -> (level: Double, charging: Bool, onAC: Bool)? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else { continue }
            let current = info[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maxCapacity = info[kIOPSMaxCapacityKey] as? Int ?? 100
            let charging = info[kIOPSIsChargingKey] as? Bool ?? false
            let onAC = (info[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            guard maxCapacity > 0 else { continue }
            return (Double(current) / Double(maxCapacity), charging, onAC)
        }
        return nil
    }

    func loadAverage() -> (Double, Double, Double) {
        var loads = [Double](repeating: 0, count: 3)
        getloadavg(&loads, 3)
        return (loads[0], loads[1], loads[2])
    }
}

// MARK: - 状态模型

struct SystemMetrics {
    var cpu: Double = 0
    var memoryRatio: Double = 0
    var memoryUsed: Int64 = 0
    var memoryTotal: Int64 = 0
    var compressedMemory: Int64 = 0
    var swapUsed: Int64 = 0
    var downSpeed: Double = 0
    var upSpeed: Double = 0
    var batteryLevel: Double?
    var charging = false
    var onAC = false
    var load: (Double, Double, Double) = (0, 0, 0)
    var disk: DiskInfo = .current()
    var uptime: TimeInterval = 0
    var cpuHistory: [Double] = []
    var memoryHistory: [Double] = []
    var netHistory: [Double] = []
}

@MainActor
final class StatusModel: ObservableObject {
    @Published var metrics = SystemMetrics()
    private let sampler = SystemSampler()
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        var next = metrics
        next.cpu = sampler.cpuUsage()
        let memory = sampler.memoryUsage()
        next.memoryRatio = memory.ratio
        next.memoryUsed = memory.used
        next.memoryTotal = memory.total
        next.compressedMemory = sampler.compressedMemory()
        next.swapUsed = sampler.swapUsed()
        let net = sampler.networkSpeed()
        next.downSpeed = net.down
        next.upSpeed = net.up
        if let battery = sampler.battery() {
            next.batteryLevel = battery.level
            next.charging = battery.charging
            next.onAC = battery.onAC
        }
        next.load = sampler.loadAverage()
        next.disk = .current()
        next.uptime = ProcessInfo.processInfo.systemUptime

        next.cpuHistory = Array((metrics.cpuHistory + [next.cpu]).suffix(40))
        next.memoryHistory = Array((metrics.memoryHistory + [next.memoryRatio]).suffix(40))
        let netValue = min(1, (net.down + net.up) / (25 * 1024 * 1024))
        next.netHistory = Array((metrics.netHistory + [netValue]).suffix(40))

        metrics = next
    }
}

// MARK: - 视图

struct StatusView: View {
    @StateObject private var model = StatusModel()
    @EnvironmentObject private var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("系统状态"))
                            .font(.display(26, weight: .bold))
                            .foregroundStyle(Theme.text)
                        Text(L("每秒采样一次，实时反映负载与资源占用"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textFaint)
                    }
                    Spacer()
                    Text(L("运行 {0}", [String(describing: (Format.uptime(model.metrics.uptime)))]))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textFaint)
                }

                HStack(spacing: 14) {
                    GaugeCard(title: L("CPU 负载"),
                              value: model.metrics.cpu,
                              detail: String(format: "%.1f%%", model.metrics.cpu * 100),
                              symbol: "cpu",
                              gradient: Theme.accentGradient,
                              history: model.metrics.cpuHistory)
                    GaugeCard(title: L("内存占用"),
                              value: model.metrics.memoryRatio,
                              detail: "\(Format.bytes(model.metrics.memoryUsed)) / \(Format.bytes(model.metrics.memoryTotal))",
                              symbol: "memorychip",
                              gradient: Theme.accentGradient,
                              history: model.metrics.memoryHistory)
                    GaugeCard(title: L("磁盘占用"),
                              value: model.metrics.disk.usedRatio,
                              detail: L("剩余 {0}", [String(describing: (Format.bytes(model.metrics.disk.free)))]),
                              symbol: "internaldrive",
                              gradient: model.metrics.disk.usedRatio > 0.85 ? Theme.warmGradient : Theme.accentGradient,
                              history: [])
                }

                HStack(spacing: 14) {
                    NetworkCard(down: model.metrics.downSpeed,
                                up: model.metrics.upSpeed,
                                history: model.metrics.netHistory)
                    VStack(spacing: 12) {
                        InfoTile(title: L("系统负载"), value: String(format: "%.2f  %.2f  %.2f",
                                                                  model.metrics.load.0, model.metrics.load.1, model.metrics.load.2),
                                 detail: L("1 / 5 / 15 分钟平均"), symbol: "chart.bar")
                        InfoTile(title: L("电池"),
                                 value: model.metrics.batteryLevel.map { String(format: "%.0f%%", $0 * 100) } ?? L("无电池"),
                                 detail: model.metrics.batteryLevel == nil ? L("台式机或未检测到") :
                                    (model.metrics.charging ? L("正在充电") : (model.metrics.onAC ? L("已接通电源") : L("使用电池"))),
                                 symbol: "battery.75")
                    }
                }

                HStack(spacing: 14) {
                    InfoTile(title: L("可用空间"), value: Format.bytes(model.metrics.disk.free),
                             detail: L("共 {0}", [String(describing: (Format.bytes(model.metrics.disk.total)))]), symbol: "externaldrive")
                    InfoTile(title: L("已用空间"), value: Format.bytes(model.metrics.disk.used),
                             detail: L("占 {0}%", [String(describing: (Int(model.metrics.disk.usedRatio * 100)))]), symbol: "chart.pie")
                    InfoTile(title: L("压缩内存/交换"),
                             value: "\(Format.bytes(model.metrics.compressedMemory)) / \(Format.bytes(model.metrics.swapUsed))",
                             detail: L("压缩 / 交换，系统自动管理"), symbol: "arrow.left.arrow.right")
                }
            }
            .padding(24)
        }
        .onAppear {
            if state.module == .status { model.start() }
        }
        .onDisappear { model.stop() }
        .onChange(of: state.module) { _, module in
            // 视图常驻用于缓存，但采样计时器只在当前页运行时开启
            if module == .status {
                model.start()
            } else {
                model.stop()
            }
        }
    }
}

private struct GaugeCard: View {
    let title: String
    let value: Double
    let detail: String
    let symbol: String
    let gradient: LinearGradient
    let history: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                Spacer()
            }

            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RingGauge(progress: value, lineWidth: 8, gradient: gradient, label: title)
                    Text("\(Int(value * 100))%")
                        .font(.numeric(13, weight: .bold))
                        .foregroundStyle(Theme.text)
                }
                .frame(width: 62, height: 62)

                VStack(alignment: .leading, spacing: 6) {
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(2)
                    if !history.isEmpty {
                        Sparkline(values: history, gradient: gradient)
                            .frame(height: 32)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14, radius: 16)
    }
}

private struct NetworkCard: View {
    let down: Double
    let up: Double
    let history: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("网络"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                Spacer()
                Text(L("实时"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textFaint)
            }
            HStack(spacing: 16) {
                speed(title: L("下载"), value: down, symbol: "arrow.down")
                speed(title: L("上传"), value: up, symbol: "arrow.up")
            }
            Sparkline(values: history)
                .frame(height: 40)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14, radius: 16)
    }

    private func speed(title: String, value: Double, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .bold))
                Text(title)
                    .font(.system(size: 10))
            }
            .foregroundStyle(Theme.textFaint)
            Text(Format.bytes(Int64(value)) + "/s")
                .font(.numeric(13, weight: .semibold))
                .foregroundStyle(Theme.text)
        }
    }
}

private struct InfoTile: View {
    let title: String
    let value: String
    let detail: String
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            IconBadge(symbol: symbol, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
                Text(value)
                    .font(.numeric(12.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 12, radius: 14)
    }
}

extension Format {
    static func uptime(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return L("{0} 天 {1} 小时", [String(describing: (days)), String(describing: (hours))]) }
        if hours > 0 { return L("{0} 小时 {1} 分", [String(describing: (hours)), String(describing: (minutes))]) }
        return L("{0} 分钟", [String(describing: (minutes))])
    }
}

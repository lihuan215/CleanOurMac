import SwiftUI
import IOKit
import IOKit.ps
import Darwin

/// 进程级资源占用采样
struct ProcessSample: Identifiable {
    let pid: Int32
    let cpu: Double
    let memory: Int64
    let name: String

    var id: Int32 { pid }
}

// MARK: - 系统采样

final class SystemSampler {
    private var previousCPU: [(busy: UInt32, total: UInt32)] = []
    /// 按网卡分别记录 32 位收发计数，用无符号差值正确处理 4GB 回绕
    private var previousNet: [String: (rx: UInt32, tx: UInt32)] = [:]
    private var previousNetTime = Date()
    private var netPrimed = false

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

        var current: [String: (rx: UInt32, tx: UInt32)] = [:]
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = pointer {
            let ifa = entry.pointee
            if let namePtr = ifa.ifa_name {
                let name = String(cString: namePtr)
                if !shouldSkipInterface(name),
                   let addr = ifa.ifa_addr,
                   addr.pointee.sa_family == UInt8(AF_LINK),
                   let data = ifa.ifa_data {
                    let stats = data.assumingMemoryBound(to: if_data.self).pointee
                    current[name] = (stats.ifi_ibytes, stats.ifi_obytes)
                }
            }
            pointer = ifa.ifa_next
        }

        let elapsed = max(0.2, now.timeIntervalSince(previousNetTime))
        var deltaDown: UInt64 = 0
        var deltaUp: UInt64 = 0
        if netPrimed {
            for (name, nowStats) in current {
                guard let prev = previousNet[name] else { continue }
                // 32 位计数器回绕时无符号差值仍然正确
                deltaDown += UInt64(nowStats.rx &- prev.rx)
                deltaUp += UInt64(nowStats.tx &- prev.tx)
            }
        }
        previousNet = current
        previousNetTime = now
        netPrimed = true
        return (Double(deltaDown) / elapsed, Double(deltaUp) / elapsed)
    }

    /// 跳过回环、隧道、AirDrop 等虚拟网卡，避免把内部流量计入实时网速
    private func shouldSkipInterface(_ name: String) -> Bool {
        let skipPrefixes = ["lo", "utun", "awdl", "llw", "bridge", "ap", "gif", "stf", "anpi"]
        return skipPrefixes.contains { name.hasPrefix($0) }
    }

    /// 内存压力等级：1 正常、2 偏高、4 紧张（无法读取时返回 0）
    func memoryPressureLevel() -> Int {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return 0 }
        return Int(level)
    }

    /// 读取电池健康度（当前最大容量 / 设计容量）与循环次数
    func batteryHealth() -> (health: Double, cycles: Int)? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        func property(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        let current = (property("AppleRawMaxCapacity") as? Int)
            ?? (property("NominalChargeCapacity") as? Int)
            ?? (property("MaxCapacity") as? Int)
        let design = property("DesignCapacity") as? Int
        let cycles = property("CycleCount") as? Int ?? 0
        guard let current, let design, design > 0 else { return nil }
        return (min(1, Double(current) / Double(design)), cycles)
    }

    /// 通过 ps 采样 CPU 占用最高的进程（只读；每几秒执行一次）
    static func sampleTopProcesses(limit: Int = 5) async -> [ProcessSample] {
        let result = await Shell.run("/bin/ps", ["-axo", "pid=,pcpu=,rss=,comm="], timeout: 5)
        guard result.ok else { return [] }
        var samples: [ProcessSample] = []
        for line in result.output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 3, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 4,
                  let pid = Int32(parts[0]),
                  let cpu = Double(parts[1]),
                  let rssKB = Int64(parts[2]) else { continue }
            let path = String(parts[3])
            let name = URL(fileURLWithPath: path).lastPathComponent
            guard !name.isEmpty else { continue }
            samples.append(ProcessSample(pid: pid, cpu: cpu,
                                         memory: rssKB * 1024,
                                         name: name))
        }
        samples.sort { lhs, rhs in
            if lhs.cpu == rhs.cpu { return lhs.memory > rhs.memory }
            return lhs.cpu > rhs.cpu
        }
        return Array(samples.prefix(limit))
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
    var batteryHealth: Double?
    var batteryCycles: Int?
    var charging = false
    var onAC = false
    var memoryPressureLevel: Int = 0
    var load: (Double, Double, Double) = (0, 0, 0)
    var disk: DiskInfo = .current()
    var uptime: TimeInterval = 0
    var cpuHistory: [Double] = []
    var memoryHistory: [Double] = []
    var netHistory: [Double] = []
}

/// 全局唯一的系统采样器：状态页与菜单栏共享同一份 CPU/内存/网络数据，避免重复采样与数值不一致
@MainActor
final class StatusModel: ObservableObject {
    static let shared = StatusModel()

    @Published var metrics = SystemMetrics()
    @Published var topProcesses: [ProcessSample] = []
    private let sampler = SystemSampler()
    private var timer: Timer?
    private var processTask: Task<Void, Never>?
    private var statusVisible = false
    private var menuBarEnabled = false

    /// 状态页当前是否可见
    func setStatusVisible(_ visible: Bool) {
        statusVisible = visible
        syncRunning()
    }

    /// 菜单栏指标是否开启
    func setMenuBarEnabled(_ enabled: Bool) {
        menuBarEnabled = enabled
        syncRunning()
    }

    private func syncRunning() {
        if statusVisible || menuBarEnabled {
            startSampling()
        } else {
            stopSampling()
        }
    }

    private func startSampling() {
        guard timer == nil else { return }
        // 预热采样：首次 CPU/网络差值没有意义
        _ = sampler.cpuUsage()
        _ = sampler.networkSpeed()
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        processTask = Task { [weak self] in
            while !Task.isCancelled {
                let samples = await SystemSampler.sampleTopProcesses()
                guard !Task.isCancelled else { break }
                self?.topProcesses = samples
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }

    private func stopSampling() {
        timer?.invalidate()
        timer = nil
        processTask?.cancel()
        processTask = nil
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
        next.memoryPressureLevel = sampler.memoryPressureLevel()
        let net = sampler.networkSpeed()
        next.downSpeed = net.down
        next.upSpeed = net.up
        if let battery = sampler.battery() {
            next.batteryLevel = battery.level
            next.charging = battery.charging
            next.onAC = battery.onAC
        }
        if let health = sampler.batteryHealth() {
            next.batteryHealth = health.health
            next.batteryCycles = health.cycles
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
    @ObservedObject private var model = StatusModel.shared
    @EnvironmentObject private var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("系统状态"))
                            .font(.display(26, weight: .bold))
                            .foregroundStyle(Theme.text)
                        Text(L("每 1.5 秒采样一次，实时反映负载与资源占用"))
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
                                 detail: batteryDetail(model.metrics),
                                 symbol: "battery.75")
                    }
                }

                HStack(spacing: 14) {
                    InfoTile(title: L("内存压力"),
                             value: pressureText(model.metrics.memoryPressureLevel),
                             detail: L("系统当前内存压力等级"), symbol: "gauge.with.dots.needle.33percent")
                    InfoTile(title: L("压缩内存 / 交换"),
                             value: "\(Format.bytes(model.metrics.compressedMemory)) / \(Format.bytes(model.metrics.swapUsed))",
                             detail: L("由系统自动管理"), symbol: "arrow.left.arrow.right")
                    InfoTile(title: L("运行时长"),
                             value: Format.uptime(model.metrics.uptime),
                             detail: L("上次启动至今"), symbol: "clock")
                }

                processCard
            }
            .padding(24)
        }
        .onAppear {
            if state.module == .status { model.setStatusVisible(true) }
        }
        .onDisappear { model.setStatusVisible(false) }
        .onChange(of: state.module) { _, module in
            // 视图常驻用于缓存，但采样只在当前页或菜单栏指标开启时运行
            model.setStatusVisible(module == .status)
        }
    }

    private func pressureText(_ level: Int) -> String {
        switch level {
        case 1: return L("正常")
        case 2: return L("偏高")
        case 4: return L("紧张")
        default: return L("未知")
        }
    }

    private func batteryDetail(_ metrics: SystemMetrics) -> String {
        guard metrics.batteryLevel != nil else { return L("台式机或未检测到") }
        var parts: [String] = [metrics.charging ? L("正在充电") : (metrics.onAC ? L("已接通电源") : L("使用电池"))]
        if let health = metrics.batteryHealth {
            parts.append(L("健康 {0}%", [String(describing: (Int((health * 100).rounded())))]))
        }
        if let cycles = metrics.batteryCycles {
            parts.append(L("循环 {0} 次", [String(describing: (cycles))]))
        }
        return parts.joined(separator: " · ")
    }

    private var processCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("CPU 占用 Top 进程"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                Spacer()
                Text(L("每 4 秒刷新"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.textFaint)
            }
            if model.topProcesses.isEmpty {
                Text(L("暂无数据"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            } else {
                VStack(spacing: 1) {
                    ForEach(model.topProcesses) { item in
                        HStack(spacing: 10) {
                            Text(item.name)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Text("PID \(item.pid)")
                                .font(.numeric(9.5))
                                .foregroundStyle(Theme.textFaint)
                            Spacer()
                            Text(Format.bytes(item.memory))
                                .font(.numeric(10))
                                .foregroundStyle(Theme.textDim)
                                .frame(width: 72, alignment: .trailing)
                            Text(String(format: "%.1f%%", item.cpu))
                                .font(.numeric(10.5, weight: .semibold))
                                .foregroundStyle(item.cpu > 20 ? Theme.warn : Theme.accent)
                                .frame(width: 52, alignment: .trailing)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14, radius: 16)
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

import Foundation
import AppKit

private struct HelperFastSample {
    var cpu: Double
    var memory: HelperMemorySnapshot
    var down: Double
    var up: Double
    var battery: HelperBatterySnapshot
    var diskName: String
    var diskTotal: Int64
    var diskFree: Int64
    var uptime: TimeInterval
}

private struct HelperSlowSample {
    var cpuTemperature: CPUTemperatureReading?
    var batteryTemperature: Double?
    var thermal: ThermalPressure
    var diskHealth: DiskHealthInfo?
    var protection: HelperProtectionSnapshot?
    var trash: (count: Int, size: Int64, accessible: Bool)?
    var bluetooth: [HelperBluetoothDevice]?
    var network: HelperSystemSampler.NetworkDetailSample
    var volumes: [HelperVolume]
}

private struct HelperProcessSample {
    var processes: [HelperProcess]
    var power: [(pid: Int32, power: Double)]
}

/// 独立菜单栏面板的数据模型：轮询硬件/系统指标，生成健康度、建议，并执行快捷动作
@MainActor
final class HelperMonitorModel: ObservableObject {
    static let shared = HelperMonitorModel()

    @Published var disk = HelperDiskSnapshot()
    @Published var memory = HelperMemorySnapshot()
    @Published var battery = HelperBatterySnapshot()
    @Published var cpu = HelperCPUSnapshot()
    @Published var network = HelperNetworkSnapshot()
    @Published var devices = HelperDevicesSnapshot()
    @Published var protection = HelperProtectionSnapshot()
    @Published var health = HelperHealth()
    @Published var appsByCPU: [HelperAppUsage] = []
    @Published var appsByMemory: [HelperAppUsage] = []
    @Published var appsByPower: [HelperAppUsage] = []
    @Published var recommendations: [HelperRecommendation] = []
    @Published var speedTesting = false
    @Published var speedTestError: String?
    @Published var purging = false
    @Published var toastMessage: String?

    private let sampler = HelperSystemSampler()
    private var fastTask: Task<Void, Never>?
    private var slowTask: Task<Void, Never>?
    private var processTask: Task<Void, Never>?
    private var rawProcesses: [HelperProcess] = []
    private var powerByPID: [Int32: Double] = [:]
    private var started = false
    private var slowTick = 0
    private var networkKey = ""
    private var connectedSince: Date?
    private var toastID = UUID()
    private var wakeObserver: NSObjectProtocol?
    private var powerInFlight = false
    private var lastPowerRefresh: Date?

    private static let dismissalPrefix = "helperRecommendationDismissed."

    private init() {}

    // MARK: - 启动与暂停

    /// 面板可见时才轮询系统指标；面板收起后停止全部采样，helper 回到零后台开销
    func setPanelVisible(_ visible: Bool) {
        if visible {
            start()
        } else {
            stop()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        slowTick = 0
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { _ in
                HardwareMonitor.resetHIDSensors()
            }
        }
        startFastLoop()
        startSlowLoop()
        startProcessLoop()
    }

    func stop() {
        guard started else { return }
        started = false
        fastTask?.cancel()
        fastTask = nil
        slowTask?.cancel()
        slowTask = nil
        processTask?.cancel()
        processTask = nil
    }

    private func startFastLoop() {
        fastTask?.cancel()
        fastTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let sampler = self.sampler
                let sample = await Task.detached(priority: .utility) { () -> HelperFastSample in
                    let cpu = sampler.cpuUsage()
                    let memory = sampler.memory()
                    let net = sampler.networkSpeed()
                    let battery = sampler.battery()
                    let disk = sampler.diskSpace()
                    let uptime = ProcessInfo.processInfo.systemUptime
                    return HelperFastSample(
                        cpu: cpu,
                        memory: memory,
                        down: net.down,
                        up: net.up,
                        battery: battery,
                        diskName: disk.name,
                        diskTotal: disk.total,
                        diskFree: disk.free,
                        uptime: uptime
                    )
                }.value
                self.applyFast(sample)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private func startSlowLoop() {
        slowTask?.cancel()
        slowTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                self.slowTick += 1
                let tick = self.slowTick
                let sampler = self.sampler
                let sample = await Task.detached(priority: .utility) { () -> HelperSlowSample in
                    // HID 温度读取一次会轮询约 47 个传感器（实测约 45 ms），降到每 10 秒一次
                    var cpuTemperature: CPUTemperatureReading?
                    var batteryTemperature: Double?
                    if tick == 1 || tick % 2 == 0 {
                        cpuTemperature = HardwareMonitor.readCPUTemperature()
                        batteryTemperature = HardwareMonitor.readBatteryTemperature()
                    }
                    let thermal = ThermalPressure(ProcessInfo.processInfo.thermalState)
                    var diskHealth: DiskHealthInfo?
                    if tick == 1 || tick % 3 == 0 {
                        diskHealth = HardwareMonitor.readDiskHealth()
                    }
                    var protection: HelperProtectionSnapshot?
                    if tick == 1 || tick % 6 == 0 {
                        protection = sampler.protection()
                    }
                    var trash: (count: Int, size: Int64, accessible: Bool)?
                    if tick == 1 || tick % 3 == 0 {
                        trash = sampler.trashSnapshot()
                    }
                    var bluetooth: [HelperBluetoothDevice]?
                    if tick == 1 || tick % 3 == 0 {
                        bluetooth = await sampler.bluetoothDevices()
                    }
                    let network = await sampler.networkDetails()
                    let volumes = sampler.externalVolumes()
                    return HelperSlowSample(
                        cpuTemperature: cpuTemperature,
                        batteryTemperature: batteryTemperature,
                        thermal: thermal,
                        diskHealth: diskHealth,
                        protection: protection,
                        trash: trash,
                        bluetooth: bluetooth,
                        network: network,
                        volumes: volumes
                    )
                }.value
                self.applySlow(sample)
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func startProcessLoop() {
        processTask?.cancel()
        processTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let sampler = self.sampler
                // 只采 ps（约 0.03 秒 CPU）；耗电排行按需在展开电池详情时再调用 top
                let processes = await Task.detached(priority: .utility) {
                    await sampler.processes()
                }.value
                self.applyProcesses(HelperProcessSample(processes: processes, power: []))
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }

    /// 按需刷新高耗电应用排行（top 单次约 0.75 秒 CPU，仅在电池详情展开且冷却结束后才执行）
    func refreshEnergyUsage(force: Bool = false) {
        guard started, !powerInFlight else { return }
        let now = Date()
        if !force, let last = lastPowerRefresh, now.timeIntervalSince(last) < 12 { return }
        powerInFlight = true
        lastPowerRefresh = now
        let sampler = self.sampler
        let needProcesses = rawProcesses.isEmpty
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) { () -> (ps: [HelperProcess], power: [(pid: Int32, power: Double)]) in
                let processes = needProcesses ? await sampler.processes() : []
                let power = await sampler.energyUsage()
                return (processes, power)
            }.value
            guard let self else { return }
            self.powerInFlight = false
            if !result.ps.isEmpty { self.rawProcesses = result.ps }
            if !result.power.isEmpty {
                var map: [Int32: Double] = [:]
                for item in result.power {
                    map[item.pid] = item.power
                }
                self.powerByPID = map
            }
            self.rebuildProcessRankings()
        }
    }

    // MARK: - 应用采样结果

    private func applyFast(_ sample: HelperFastSample) {
        disk.volumeName = sample.diskName
        disk.total = sample.diskTotal
        disk.free = sample.diskFree
        memory = sample.memory

        var nextBattery = sample.battery
        nextBattery.temperatureC = battery.temperatureC
        battery = nextBattery

        var nextCPU = cpu
        nextCPU.usage = sample.cpu
        nextCPU.uptime = sample.uptime
        nextCPU.history = Array((cpu.history + [sample.cpu]).suffix(40))
        nextCPU.temperature = cpu.temperature
        nextCPU.thermal = cpu.thermal
        cpu = nextCPU

        var nextNetwork = network
        nextNetwork.download = sample.down
        nextNetwork.upload = sample.up
        let point = min(1, (sample.down + sample.up) / (25 * 1024 * 1024))
        nextNetwork.history = Array((network.history + [point]).suffix(40))
        network = nextNetwork

        recomputeDerived()
    }

    private func applySlow(_ sample: HelperSlowSample) {
        var nextCPU = cpu
        nextCPU.temperature = sample.cpuTemperature
        nextCPU.thermal = sample.thermal
        cpu = nextCPU

        var nextBattery = battery
        nextBattery.temperatureC = sample.batteryTemperature
        battery = nextBattery

        if let diskHealth = sample.diskHealth {
            disk.health = diskHealth
        }
        if let protection = sample.protection {
            self.protection = protection
        }
        if let trash = sample.trash {
            disk.trashCount = trash.count
            disk.trashSize = trash.size
            disk.trashAccessible = trash.accessible
        }
        if let bluetooth = sample.bluetooth {
            devices.bluetooth = HelperParsers.orderedDevices(bluetooth)
        }
        devices.volumes = sample.volumes
        devices.externalDisplayCount = max(0, NSScreen.screens.count - 1)

        let details = sample.network
        var nextNetwork = network
        nextNetwork.interfaceName = details.interfaceName
        nextNetwork.interfaceType = details.interfaceType
        nextNetwork.ssid = details.ssid
        nextNetwork.security = details.security
        nextNetwork.isWiFi = details.isWiFi
        nextNetwork.vpnName = details.vpnName
        nextNetwork.isConnected = details.isConnected

        let key = "\(details.interfaceName)|\(details.ssid ?? "")|\(details.security)|\(details.vpnName ?? "")"
        if key != networkKey || connectedSince == nil {
            networkKey = key
            connectedSince = details.isConnected ? Date() : nil
        }
        nextNetwork.connectedSince = connectedSince
        network = nextNetwork

        recomputeDerived()
    }

    private func applyProcesses(_ sample: HelperProcessSample) {
        rawProcesses = sample.processes
        if !sample.power.isEmpty {
            var map: [Int32: Double] = [:]
            for item in sample.power {
                map[item.pid] = item.power
            }
            powerByPID = map
        }
        rebuildProcessRankings()
    }

    private func rebuildProcessRankings() {
        let byPid = Dictionary(rawProcesses.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var pidSet = Set<Int32>()
        for process in rawProcesses.sorted(by: { $0.cpu > $1.cpu }).prefix(15) {
            pidSet.insert(process.pid)
        }
        for process in rawProcesses.sorted(by: { $0.memory > $1.memory }).prefix(15) {
            pidSet.insert(process.pid)
        }
        for item in powerByPID.sorted(by: { $0.value > $1.value }).prefix(12) {
            pidSet.insert(item.key)
        }

        var usageByPid: [Int32: HelperAppUsage] = [:]
        for pid in pidSet {
            guard let process = byPid[pid],
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular else { continue }
            let bundleID = app.bundleIdentifier ?? ""
            guard !bundleID.hasPrefix("com.cleanourmac.") else { continue }
            usageByPid[pid] = HelperAppUsage(
                pid: pid,
                name: app.localizedName ?? process.name,
                cpu: process.cpu,
                memory: process.memory,
                power: powerByPID[pid] ?? 0
            )
        }

        let usages = Array(usageByPid.values)
        appsByCPU = Array(usages.sorted { $0.cpu > $1.cpu }.prefix(5))
        appsByMemory = Array(usages.sorted { $0.memory > $1.memory }.prefix(5))
        appsByPower = Array(usages.filter { $0.power > 0.05 }.sorted { $0.power > $1.power }.prefix(4))
    }

    // MARK: - 健康度与建议

    private func recomputeDerived() {
        health = HelperHealth.compute(
            disk: disk,
            memory: memory,
            battery: battery,
            cpu: cpu,
            protection: protection
        )
        recommendations = buildRecommendations()
    }

    private func isDismissed(_ id: String) -> Bool {
        guard let date = MenuBarShared.defaults.object(forKey: Self.dismissalPrefix + id) as? Date else { return false }
        return Date().timeIntervalSince(date) < 30 * 24 * 3600
    }

    private func buildRecommendations() -> [HelperRecommendation] {
        var list: [HelperRecommendation] = []

        if disk.trashAccessible, disk.trashCount > 0, disk.trashSize >= 1_000_000_000, !isDismissed("trash") {
            list.append(HelperRecommendation(
                id: "trash",
                symbol: "trash",
                title: L("废纸篓占用较多空间"),
                detail: L("废纸篓中有 {0} 项，约 {1}", [
                    String(describing: disk.trashCount),
                    HelperFormat.bytes(disk.trashSize)
                ]),
                actionTitle: L("清空废纸篓"),
                action: .emptyTrash
            ))
        }
        if memory.pressure == .warning || memory.pressure == .critical, !isDismissed("memory") {
            list.append(HelperRecommendation(
                id: "memory",
                symbol: "memorychip",
                title: L("内存压力偏高"),
                detail: L("可释放可回收内存，或关闭占用较高的应用"),
                actionTitle: L("释放内存"),
                action: .freeMemory
            ))
        }
        if disk.total > 0, disk.freeRatio < 0.10, !isDismissed("disk") {
            list.append(HelperRecommendation(
                id: "disk",
                symbol: "internaldrive",
                title: L("启动磁盘空间不足"),
                detail: L("仅剩 {0}，打开主界面进行清理", [HelperFormat.bytes(disk.free)]),
                actionTitle: L("打开主界面"),
                action: .openMain
            ))
        }
        if cpu.uptime > 7 * 86400, !isDismissed("uptime") {
            list.append(HelperRecommendation(
                id: "uptime",
                symbol: "clock",
                title: L("已连续运行 {0}", [HelperFormat.uptime(cpu.uptime)]),
                detail: L("适时重启有助于释放系统缓存并保持流畅"),
                actionTitle: nil,
                action: nil
            ))
        }
        return list
    }

    func dismissRecommendation(_ id: String) {
        MenuBarShared.defaults.set(Date(), forKey: Self.dismissalPrefix + id)
        recommendations = buildRecommendations()
    }

    // MARK: - 快捷动作

    func showToast(_ text: String) {
        toastMessage = text
        let stamp = UUID()
        toastID = stamp
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, self.toastID == stamp else { return }
            self.toastMessage = nil
        }
    }

    func freeMemory() async {
        guard !purging else { return }
        purging = true
        let outcome = await Task.detached(priority: .userInitiated) {
            HardwareMonitor.purgePurgeableMemory()
        }.value
        purging = false
        showToast(outcome.message)
    }

    func requestEmptyTrash() {
        guard disk.trashAccessible else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = L("需要完全磁盘访问权限")
            alert.informativeText = L("清空废纸篓需要完全磁盘访问权限，请在系统设置中授权后重试。")
            alert.addButton(withTitle: L("去授权"))
            alert.addButton(withTitle: L("取消"))
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            }
            return
        }
        guard disk.trashCount > 0 else {
            showToast(L("废纸篓已经是空的"))
            return
        }

        let count = disk.trashCount
        let size = disk.trashSize
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("清空废纸篓？")
        alert.informativeText = L("将永久删除废纸篓中的 {0} 项（约 {1}），清空后无法恢复。", [
            String(describing: count),
            HelperFormat.bytes(size)
        ])
        let confirm = alert.addButton(withTitle: L("清空废纸篓"))
        confirm.hasDestructiveAction = true
        alert.addButton(withTitle: L("取消"))
        if alert.runModal() == .alertFirstButtonReturn {
            Task { await performEmptyTrash(freedEstimate: size) }
        }
    }

    private func performEmptyTrash(freedEstimate: Int64) async {
        let sampler = self.sampler
        let outcome = await Task.detached(priority: .userInitiated) { () -> (removed: Int, failed: Int) in
            let trashURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash", isDirectory: true)
            guard let urls = try? FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil, options: []) else {
                return (0, 0)
            }
            var removed = 0
            var failed = 0
            for url in urls {
                do {
                    try FileManager.default.removeItem(at: url)
                    removed += 1
                } catch {
                    failed += 1
                }
            }
            return (removed, failed)
        }.value
        let snapshot = await Task.detached(priority: .utility) { sampler.trashSnapshot() }.value
        disk.trashCount = snapshot.count
        disk.trashSize = snapshot.size
        disk.trashAccessible = snapshot.accessible

        if outcome.failed > 0 {
            showToast(L("已删除 {0} 项，{1} 项未能删除", [
                String(describing: outcome.removed),
                String(describing: outcome.failed)
            ]))
        } else if outcome.removed == 0 {
            showToast(L("废纸篓已经是空的"))
        } else {
            showToast(L("废纸篓已清空，释放 {0}", [HelperFormat.bytes(freedEstimate)]))
        }
    }

    func quitApp(_ usage: HelperAppUsage) {
        guard let app = NSRunningApplication(processIdentifier: usage.pid) else { return }
        guard app.terminate() else {
            showToast(L("无法退出 {0}", [usage.name]))
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if !app.isTerminated, let self {
                self.showToast(L("{0} 未能退出，可能需要手动处理", [usage.name]))
            }
        }
    }

    func runSpeedTest() async {
        guard !speedTesting else { return }
        speedTesting = true
        speedTestError = nil
        let sampler = self.sampler
        let result = await Task.detached(priority: .userInitiated) { await sampler.speedTest() }.value
        speedTesting = false
        if let result {
            var next = network
            next.speedTest = result
            network = next
        } else {
            speedTestError = L("测速失败，请检查网络连接")
        }
    }
}

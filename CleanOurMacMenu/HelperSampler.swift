import Foundation
import AppKit
import IOKit
import IOKit.ps
import Darwin

/// 独立菜单栏进程的系统采样器：进程内直接读取系统计数器与命令输出，不依赖任何第三方工具
final class HelperSystemSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var previousCPU: [(busy: UInt32, total: UInt32)] = []
    private var previousNet: [String: (rx: UInt32, tx: UInt32)] = [:]
    private var previousNetTime = Date()
    private var netPrimed = false

    // MARK: - CPU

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

        lock.lock()
        let previous = previousCPU
        previousCPU = current
        lock.unlock()

        guard previous.count == current.count, !current.isEmpty else { return 0 }
        var deltaBusy: Double = 0
        var deltaTotal: Double = 0
        for (index, now) in current.enumerated() {
            let old = previous[index]
            if now.total < old.total { continue }
            deltaBusy += Double(now.busy &- old.busy)
            deltaTotal += Double(now.total &- old.total)
        }
        guard deltaTotal > 0 else { return 0 }
        return min(1, max(0, deltaBusy / deltaTotal))
    }

    // MARK: - 内存

    func memory() -> HelperMemorySnapshot {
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
        guard result == KERN_SUCCESS else {
            return HelperMemorySnapshot(total: total)
        }

        let page = Int64(pageSize)
        let active = Int64(stats.active_count) * page
        let wired = Int64(stats.wire_count) * page
        let compressed = Int64(stats.compressor_page_count) * page
        let used = active + wired + compressed
        return HelperMemorySnapshot(
            total: total,
            used: used,
            systemBytes: wired + compressed,
            appBytes: active,
            availableBytes: max(0, total - used),
            compressed: compressed,
            swapUsed: swapUsed(),
            pressure: HelperMemoryPressure(level: memoryPressureLevel())
        )
    }

    private func swapUsed() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return Int64(usage.xsu_used)
    }

    private func memoryPressureLevel() -> Int {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return 0 }
        return Int(level)
    }

    // MARK: - 网络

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
                if !Self.shouldSkipInterface(name),
                   let addr = ifa.ifa_addr,
                   addr.pointee.sa_family == UInt8(AF_LINK),
                   let data = ifa.ifa_data {
                    let stats = data.assumingMemoryBound(to: if_data.self).pointee
                    current[name] = (stats.ifi_ibytes, stats.ifi_obytes)
                }
            }
            pointer = ifa.ifa_next
        }

        lock.lock()
        let elapsed = max(0.2, now.timeIntervalSince(previousNetTime))
        var deltaDown: UInt64 = 0
        var deltaUp: UInt64 = 0
        if netPrimed {
            for (name, nowStats) in current {
                guard let prev = previousNet[name] else { continue }
                deltaDown += UInt64(nowStats.rx &- prev.rx)
                deltaUp += UInt64(nowStats.tx &- prev.tx)
            }
        }
        previousNet = current
        previousNetTime = now
        netPrimed = true
        lock.unlock()

        return (Double(deltaDown) / elapsed, Double(deltaUp) / elapsed)
    }

    private static func shouldSkipInterface(_ name: String) -> Bool {
        let skipPrefixes = ["lo", "utun", "awdl", "llw", "bridge", "ap", "gif", "stf", "anpi"]
        return skipPrefixes.contains { name.hasPrefix($0) }
    }

    private func primaryInterfaceName() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var candidates: [String] = []
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = pointer {
            let ifa = entry.pointee
            if let namePtr = ifa.ifa_name,
               let addr = ifa.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: namePtr)
                let flags = Int32(ifa.ifa_flags)
                let up = (flags & IFF_UP) != 0
                let running = (flags & IFF_RUNNING) != 0
                let loopback = (flags & IFF_LOOPBACK) != 0
                if up && running && !loopback && !Self.shouldSkipInterface(name) && !candidates.contains(name) {
                    candidates.append(name)
                }
            }
            pointer = ifa.ifa_next
        }
        if candidates.contains("en0") { return "en0" }
        return candidates.first
    }

    struct NetworkDetailSample: Sendable {
        var interfaceName: String
        var interfaceType: String
        var ssid: String?
        var security: String
        var isWiFi: Bool
        var vpnName: String?
        var isConnected: Bool
    }

    func networkDetails() async -> NetworkDetailSample {
        let vpn = await vpnName()
        guard let iface = primaryInterfaceName() else {
            return NetworkDetailSample(interfaceName: "", interfaceType: "", ssid: nil, security: "", isWiFi: false, vpnName: vpn, isConnected: false)
        }
        let (_, data) = await HelperProcessRunner.run("/usr/sbin/ipconfig", ["getsummary", iface], timeout: 4)
        let parsed = HelperParsers.parseIPConfig(String(data: data, encoding: .utf8) ?? "")
        let type = parsed?.interfaceType ?? ""
        let isWiFi = type.lowercased().contains("wifi") || !(parsed?.security ?? "").isEmpty
        return NetworkDetailSample(
            interfaceName: iface,
            interfaceType: type,
            ssid: parsed?.ssid,
            security: parsed?.security ?? "",
            isWiFi: isWiFi,
            vpnName: vpn,
            isConnected: parsed?.isConnected ?? false
        )
    }

    private func vpnName() async -> String? {
        let (_, data) = await HelperProcessRunner.run("/usr/sbin/scutil", ["--nc", "list"], timeout: 4)
        return HelperParsers.parseVPN(String(data: data, encoding: .utf8) ?? "")
    }

    func speedTest() async -> HelperSpeedTestResult? {
        let (_, data) = await HelperProcessRunner.run("/usr/bin/networkQuality", ["-c", "-M", "10"], timeout: 35)
        return HelperParsers.parseNetworkQuality(data)
    }

    // MARK: - 磁盘与废纸篓

    func diskSpace() -> (name: String, total: Int64, free: Int64) {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return ("Macintosh HD", 0, 0)
        }
        return (
            values.volumeName ?? "Macintosh HD",
            Int64(values.volumeTotalCapacity ?? 0),
            Int64(values.volumeAvailableCapacityForImportantUsage ?? 0)
        )
    }

    func trashSnapshot() -> (count: Int, size: Int64, accessible: Bool) {
        let trashURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash", isDirectory: true)
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil, options: [])
        } catch {
            let code = (error as NSError).code
            return (0, 0, code == NSFileReadNoSuchFileError)
        }
        var count = 0
        var size: Int64 = 0
        for url in urls {
            count += 1
            size += Self.allocatedSize(of: url)
        }
        return (count, size, true)
    }

    private static func allocatedSize(of url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
            return Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey],
            options: []
        ) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    // MARK: - 电池

    func battery() -> HelperBatterySnapshot {
        var snap = HelperBatterySnapshot()
        let reg = batteryRegistry()
        snap.health = reg.health
        snap.cycles = reg.cycles
        snap.fullyCharged = reg.fullyCharged

        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else { continue }
                let current = info[kIOPSCurrentCapacityKey] as? Int ?? 0
                let maxCapacity = info[kIOPSMaxCapacityKey] as? Int ?? 100
                guard maxCapacity > 0 else { continue }
                snap.present = true
                snap.level = Double(current) / Double(maxCapacity)
                snap.charging = info[kIOPSIsChargingKey] as? Bool ?? false
                snap.onAC = (info[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
                break
            }
        }

        if snap.present {
            if snap.charging {
                snap.timeToFullMinutes = reg.timeToFull
            } else if !snap.onAC {
                snap.timeRemainingMinutes = reg.timeRemaining
            }
        }
        return snap
    }

    private func batteryRegistry() -> (health: Double?, cycles: Int?, timeRemaining: Int?, timeToFull: Int?, fullyCharged: Bool) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return (nil, nil, nil, nil, false) }
        defer { IOObjectRelease(service) }

        func property(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }

        let current = (property("AppleRawMaxCapacity") as? Int)
            ?? (property("NominalChargeCapacity") as? Int)
            ?? (property("MaxCapacity") as? Int)
        let design = property("DesignCapacity") as? Int
        let cycles = property("CycleCount") as? Int
        let rawTimeRemaining = property("TimeRemaining") as? Int
        let fullyCharged = (property("FullyCharged") as? NSNumber)?.boolValue ?? false

        var avgToEmpty: Int?
        var avgToFull: Int?
        if let data = property("BatteryData") as? [String: Any] {
            avgToEmpty = (data["AvgTimeToEmpty"] as? NSNumber)?.intValue
            avgToFull = (data["AvgTimeToFull"] as? NSNumber)?.intValue
        }

        var health: Double?
        if let current, let design, design > 0 {
            health = min(1, Double(current) / Double(design))
        }

        func validMinutes(_ value: Int?) -> Int? {
            guard let value, value > 0, value < 6000 else { return nil }
            return value
        }

        return (
            health,
            cycles,
            validMinutes(avgToEmpty) ?? validMinutes(rawTimeRemaining),
            validMinutes(avgToFull),
            fullyCharged
        )
    }

    // MARK: - 进程

    func processes() async -> [HelperProcess] {
        let (_, data) = await HelperProcessRunner.run("/bin/ps", ["-axo", "pid=,pcpu=,rss=,comm="], timeout: 5)
        return HelperParsers.parsePS(String(data: data, encoding: .utf8) ?? "")
    }

    func energyUsage() async -> [(pid: Int32, power: Double)] {
        let (_, data) = await HelperProcessRunner.run(
            "/usr/bin/top",
            ["-l", "1", "-n", "40", "-o", "power", "-stats", "pid,power"],
            timeout: 6
        )
        return HelperParsers.parseTopPower(String(data: data, encoding: .utf8) ?? "")
    }

    // MARK: - 连接设备

    func externalVolumes() -> [HelperVolume] {
        let keys: [URLResourceKey] = [
            .volumeIsRemovableKey,
            .volumeIsInternalKey,
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey
        ]
        let keySet = Set(keys)
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else { return [] }

        return urls.compactMap { url -> HelperVolume? in
            guard let values = try? url.resourceValues(forKeys: keySet) else { return nil }
            let isRemovable = values.volumeIsRemovable ?? false
            let isInternal = values.volumeIsInternal ?? true
            guard isRemovable || !isInternal else { return nil }
            return HelperVolume(
                id: url.path,
                name: values.volumeName ?? url.lastPathComponent,
                total: Int64(values.volumeTotalCapacity ?? 0),
                free: Int64(values.volumeAvailableCapacity ?? 0)
            )
        }
    }

    func bluetoothDevices() async -> [HelperBluetoothDevice] {
        let (_, data) = await HelperProcessRunner.run("/usr/sbin/system_profiler", ["SPBluetoothDataType"], timeout: 6)
        return HelperParsers.parseBluetooth(String(data: data, encoding: .utf8) ?? "")
    }

    // MARK: - 保护状态（系统 XProtect 与 FDA）

    func protection() -> HelperProtectionSnapshot {
        HelperProtectionSnapshot(xprotectVersion: readXProtectVersion(), fullDiskAccessGranted: fullDiskAccessGranted())
    }

    private func readXProtectVersion() -> String? {
        let paths = [
            "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Resources/XProtect.meta.plist",
            "/private/var/protected/xprotect/XProtect.bundle/Contents/Resources/XProtect.meta.plist"
        ]
        var best: Double?
        for path in paths {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
            if let number = plist["Version"] as? NSNumber {
                best = max(best ?? 0, number.doubleValue)
            } else if let text = plist["Version"] as? String, let value = Double(text) {
                best = max(best ?? 0, value)
            }
        }
        guard let best else { return nil }
        return String(format: "%.0f", best)
    }

    private func fullDiskAccessGranted() -> Bool? {
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/Library/Safari",
            "\(home)/Library/Mail",
            "\(home)/Library/Messages",
            "\(home)/Library/Application Support/MobileSync",
            "/Library/Application Support/com.apple.TCC"
        ]
        var sawDenied = false
        var sawReadable = false
        for path in candidates {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: path)
                sawReadable = true
            } catch let error as NSError {
                if error.code == NSFileReadNoPermissionError || error.code == Int(EACCES) || error.code == Int(EPERM) {
                    sawDenied = true
                }
            }
        }
        if sawDenied { return false }
        return sawReadable ? true : nil
    }
}

// MARK: - 子进程封装

enum HelperProcessRunner {
    static func run(_ path: String, _ args: [String], timeout: TimeInterval) async -> (status: Int32, data: Data) {
        await withCheckedContinuation { (continuation: CheckedContinuation<(status: Int32, data: Data), Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = args
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: (-1, Data()))
                    return
                }

                let timedOut = LockedFlag()
                let timer = DispatchWorkItem {
                    guard process.isRunning else { return }
                    timedOut.set()
                    process.terminate()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
                        if process.isRunning {
                            kill(process.processIdentifier, SIGKILL)
                        }
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timer)

                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timer.cancel()
                continuation.resume(returning: (timedOut.value ? -2 : process.terminationStatus, data))
            }
        }
    }
}

private final class LockedFlag {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

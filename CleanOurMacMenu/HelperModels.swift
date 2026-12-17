import Foundation

// MARK: - 分区

enum HelperSection: String, CaseIterable, Identifiable {
    case protection
    case storage
    case memory
    case battery
    case cpu
    case network
    case devices

    var id: String { rawValue }
}

// MARK: - 快照模型

struct HelperDiskSnapshot: Equatable {
    var volumeName: String = "Macintosh HD"
    var total: Int64 = 0
    var free: Int64 = 0
    var trashCount: Int = 0
    var trashSize: Int64 = 0
    var trashAccessible: Bool = true
    var health: DiskHealthInfo?

    var usedRatio: Double {
        total > 0 ? min(1, max(0, Double(total - free) / Double(total))) : 0
    }

    var freeRatio: Double {
        max(0, 1 - usedRatio)
    }
}

enum HelperMemoryPressure: Equatable {
    case normal
    case warning
    case critical
    case unknown

    init(level: Int) {
        switch level {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unknown
        }
    }

    var title: String {
        switch self {
        case .normal: return L("正常")
        case .warning: return L("偏高")
        case .critical: return L("紧张")
        case .unknown: return L("未知")
        }
    }
}

struct HelperMemorySnapshot: Equatable {
    var total: Int64 = 0
    var used: Int64 = 0
    var systemBytes: Int64 = 0
    var appBytes: Int64 = 0
    var availableBytes: Int64 = 0
    var compressed: Int64 = 0
    var swapUsed: Int64 = 0
    var pressure: HelperMemoryPressure = .unknown

    var usageRatio: Double {
        total > 0 ? min(1, max(0, Double(used) / Double(total))) : 0
    }
}

struct HelperBatterySnapshot: Equatable {
    var present = false
    var level: Double = 0
    var charging = false
    var onAC = false
    var fullyCharged = false
    var health: Double?
    var cycles: Int?
    var temperatureC: Double?
    var timeRemainingMinutes: Int?
    var timeToFullMinutes: Int?
}

struct HelperCPUSnapshot: Equatable {
    var usage: Double = 0
    var history: [Double] = []
    var temperature: CPUTemperatureReading?
    var thermal: ThermalPressure = .nominal
    var uptime: TimeInterval = 0
}

struct HelperSpeedTestResult: Equatable {
    var downloadMbps: Double
    var uploadMbps: Double
    var date: Date
}

struct HelperNetworkSnapshot: Equatable {
    var download: Double = 0
    var upload: Double = 0
    var history: [Double] = []
    var interfaceName: String = ""
    var interfaceType: String = ""
    var ssid: String?
    var security: String = ""
    var isWiFi = false
    var vpnName: String?
    var isConnected = false
    var connectedSince: Date?
    var speedTest: HelperSpeedTestResult?

    var ssidNeedsPermission: Bool {
        isWiFi && ssid == nil
    }
}

struct HelperVolume: Identifiable, Equatable {
    let id: String
    let name: String
    let total: Int64
    let free: Int64

    var usedRatio: Double {
        total > 0 ? min(1, max(0, Double(total - free) / Double(total))) : 0
    }
}

struct HelperBluetoothDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let connected: Bool
    let batteries: [String: Int]

    var lowestBattery: Int? {
        batteries.values.min()
    }

    var batterySummary: String {
        guard !batteries.isEmpty else { return "" }
        if batteries.count == 1, let value = batteries["电量"] ?? batteries.values.first {
            return "\(value)%"
        }
        return ["左耳", "右耳", "充电盒"].compactMap { key in
            let localizedKey = L(key)
            guard let value = batteries[key] ?? batteries[localizedKey] else { return nil }
            return "\(localizedKey) \(value)%"
        }.joined(separator: " · ")
    }
}

struct HelperDevicesSnapshot: Equatable {
    var volumes: [HelperVolume] = []
    var externalDisplayCount = 0
    var bluetooth: [HelperBluetoothDevice] = []
}

struct HelperProtectionSnapshot: Equatable {
    var xprotectVersion: String?
    var fullDiskAccessGranted: Bool?
}

struct HelperProcess: Identifiable, Equatable {
    let pid: Int32
    let name: String
    let cpu: Double
    let memory: Int64

    var id: Int32 { pid }
}

struct HelperAppUsage: Identifiable, Equatable {
    let pid: Int32
    let name: String
    let cpu: Double
    let memory: Int64
    let power: Double

    var id: Int32 { pid }
}

// MARK: - 健康评分

enum HelperHealthTier: Int, Comparable {
    case critical = 0
    case attention = 1
    case fair = 2
    case good = 3
    case excellent = 4

    init(score: Int) {
        switch score {
        case 90...: self = .excellent
        case 75..<90: self = .good
        case 60..<75: self = .fair
        case 40..<60: self = .attention
        default: self = .critical
        }
    }

    var title: String {
        switch self {
        case .excellent: return L("极佳")
        case .good: return L("良好")
        case .fair: return L("一般")
        case .attention: return L("需要注意")
        case .critical: return L("严重")
        }
    }

    static func < (lhs: HelperHealthTier, rhs: HelperHealthTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum HelperFactorStatus: Equatable {
    case good
    case warning
    case critical
}

struct HelperHealthFactor: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let status: HelperFactorStatus
}

struct HelperHealth: Equatable {
    var score: Int = 100
    var tier: HelperHealthTier = .excellent
    var factors: [HelperHealthFactor] = []

    /// 对齐 CleanMyMac 健康度口径：磁盘空间、磁盘健康、内存压力、电池健康、运行时长、热压力与权限
    static func compute(
        disk: HelperDiskSnapshot,
        memory: HelperMemorySnapshot,
        battery: HelperBatterySnapshot,
        cpu: HelperCPUSnapshot,
        protection: HelperProtectionSnapshot
    ) -> HelperHealth {
        var score = 100
        var factors: [HelperHealthFactor] = []

        // 磁盘空间
        if disk.total > 0 {
            if disk.freeRatio < 0.10 {
                score -= 30
                factors.append(HelperHealthFactor(
                    id: "disk",
                    title: L("磁盘空间不足"),
                    detail: L("仅剩 {0}（{1}%）可用", [
                        HelperFormat.bytes(disk.free),
                        String(describing: Int((disk.freeRatio * 100).rounded()))
                    ]),
                    status: .critical
                ))
            } else if disk.freeRatio < 0.15 {
                score -= 20
                factors.append(HelperHealthFactor(
                    id: "disk",
                    title: L("磁盘空间偏低"),
                    detail: L("剩余 {0}（{1}%），建议保持在 15% 以上", [
                        HelperFormat.bytes(disk.free),
                        String(describing: Int((disk.freeRatio * 100).rounded()))
                    ]),
                    status: .warning
                ))
            } else if disk.freeRatio < 0.25 {
                score -= 8
                factors.append(HelperHealthFactor(
                    id: "disk",
                    title: L("磁盘空间偏紧"),
                    detail: L("剩余 {0}", [HelperFormat.bytes(disk.free)]),
                    status: .warning
                ))
            } else {
                factors.append(HelperHealthFactor(
                    id: "disk",
                    title: L("磁盘空间充足"),
                    detail: L("剩余 {0}", [HelperFormat.bytes(disk.free)]),
                    status: .good
                ))
            }
        }

        // 磁盘健康
        if let health = disk.health {
            switch health.status {
            case .normal:
                factors.append(HelperHealthFactor(
                    id: "diskHealth",
                    title: L("磁盘健康正常"),
                    detail: L("剩余寿命 {0}%", [String(describing: health.remainingLife)]),
                    status: .good
                ))
            case .warning:
                score -= 15
                factors.append(HelperHealthFactor(
                    id: "diskHealth",
                    title: L("磁盘寿命偏低"),
                    detail: L("剩余寿命 {0}%，建议尽快备份", [String(describing: health.remainingLife)]),
                    status: .warning
                ))
            case .critical:
                score -= 40
                factors.append(HelperHealthFactor(
                    id: "diskHealth",
                    title: L("磁盘健康异常"),
                    detail: L("SMART 报告严重状态，请立即备份"),
                    status: .critical
                ))
            }
        }

        // 内存压力
        switch memory.pressure {
        case .critical:
            score -= 15
            factors.append(HelperHealthFactor(
                id: "memory",
                title: L("内存压力紧张"),
                detail: L("可释放可回收内存或关闭占用高的应用"),
                status: .critical
            ))
        case .warning:
            score -= 8
            factors.append(HelperHealthFactor(
                id: "memory",
                title: L("内存压力偏高"),
                detail: L("内存占用 {0}%", [String(describing: Int((memory.usageRatio * 100).rounded()))]),
                status: .warning
            ))
        case .normal:
            factors.append(HelperHealthFactor(
                id: "memory",
                title: L("内存压力正常"),
                detail: L("内存占用 {0}%", [String(describing: Int((memory.usageRatio * 100).rounded()))]),
                status: .good
            ))
        case .unknown:
            break
        }

        // 电池健康
        if battery.present, let health = battery.health {
            let percent = Int((health * 100).rounded())
            if health < 0.70 {
                score -= 15
                factors.append(HelperHealthFactor(
                    id: "battery",
                    title: L("电池健康偏低"),
                    detail: L("当前最大容量 {0}%，建议预约检修", [String(describing: percent)]),
                    status: .critical
                ))
            } else if health < 0.80 {
                score -= 8
                factors.append(HelperHealthFactor(
                    id: "battery",
                    title: L("电池健康偏低"),
                    detail: L("当前最大容量 {0}%", [String(describing: percent)]),
                    status: .warning
                ))
            } else {
                factors.append(HelperHealthFactor(
                    id: "battery",
                    title: L("电池健康良好"),
                    detail: L("当前最大容量 {0}%", [String(describing: percent)]),
                    status: .good
                ))
            }
        }

        // 运行时长
        let days = Int(cpu.uptime / 86400)
        if days >= 14 {
            score -= 10
            factors.append(HelperHealthFactor(
                id: "uptime",
                title: L("连续运行时间较长"),
                detail: L("已连续运行 {0} 天，建议适时重启", [String(describing: days)]),
                status: .warning
            ))
        } else if days >= 7 {
            score -= 5
            factors.append(HelperHealthFactor(
                id: "uptime",
                title: L("已连续运行 {0} 天", [String(describing: days)]),
                detail: L("重启有助于释放系统缓存"),
                status: .warning
            ))
        } else {
            factors.append(HelperHealthFactor(
                id: "uptime",
                title: L("运行状态稳定"),
                detail: L("已运行 {0}", [HelperFormat.uptime(cpu.uptime)]),
                status: .good
            ))
        }

        // 热压力
        if let temp = cpu.temperature, temp.hottest >= 76 {
            score -= 10
            factors.append(HelperHealthFactor(
                id: "thermal",
                title: L("CPU 温度偏高"),
                detail: L("最高 {0}，建议关闭高占用应用", [HelperFormat.temperature(temp.hottest)]),
                status: .warning
            ))
        } else if cpu.thermal == .serious || cpu.thermal == .critical {
            score -= 8
            factors.append(HelperHealthFactor(
                id: "thermal",
                title: L("系统热压力偏高"),
                detail: L("当前热压力：{0}", [cpu.thermal.title]),
                status: .warning
            ))
        }

        // 完全磁盘访问
        if protection.fullDiskAccessGranted == false {
            score -= 5
            factors.append(HelperHealthFactor(
                id: "fda",
                title: L("未获得完全磁盘访问权限"),
                detail: L("部分受保护目录不会被扫描"),
                status: .warning
            ))
        } else if protection.fullDiskAccessGranted == true {
            factors.append(HelperHealthFactor(
                id: "fda",
                title: L("完全磁盘访问已授权"),
                detail: L("受保护目录可正常读取"),
                status: .good
            ))
        }

        score = max(0, min(100, score))
        return HelperHealth(score: score, tier: HelperHealthTier(score: score), factors: factors)
    }

    /// 健康卡片副标题：优先展示需要关注的因素
    var summary: String {
        let notable = factors.filter { $0.status != .good }
        let pick = notable.isEmpty ? factors.filter { $0.status == .good } : notable
        return pick.prefix(2).map(\.title).joined(separator: " · ")
    }
}

// MARK: - 建议

struct HelperRecommendation: Identifiable, Equatable {
    enum Action: String, Equatable {
        case emptyTrash
        case freeMemory
        case openMain
    }

    let id: String
    let symbol: String
    let title: String
    let detail: String
    let actionTitle: String?
    let action: Action?
}

// MARK: - 格式化

enum HelperFormat {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, value), countStyle: .file)
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        let value = max(0, bytesPerSecond)
        if value < 1024 { return String(format: "%.0f B/s", value) }
        let kb = value / 1024
        if kb < 1024 { return String(format: "%.1f KB/s", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: "%.1f MB/s", mb) }
        return String(format: "%.2f GB/s", mb / 1024)
    }

    static func uptime(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return L("{0} 天 {1} 小时", [String(describing: days), String(describing: hours)]) }
        if hours > 0 { return L("{0} 小时 {1} 分", [String(describing: hours), String(describing: minutes)]) }
        return L("{0} 分钟", [String(describing: minutes)])
    }

    static func minutes(_ minutes: Int) -> String {
        if minutes < 60 { return L("{0} 分钟", [String(describing: minutes)]) }
        return L("{0} 小时 {1} 分", [String(describing: minutes / 60), String(describing: minutes % 60)])
    }

    static func temperature(_ value: Double) -> String {
        String(format: "%.0f°C", value)
    }

    static func percent(_ ratio: Double) -> String {
        "\(Int((min(1, max(0, ratio)) * 100).rounded()))%"
    }
}

// MARK: - 纯解析函数

struct HelperNetworkDetails: Equatable {
    var ssid: String?
    var interfaceType: String
    var security: String
    var isConnected: Bool
}

enum HelperParsers {
    static func parsePS(_ output: String) -> [HelperProcess] {
        var samples: [HelperProcess] = []
        for line in output.components(separatedBy: "\n") {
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
            samples.append(HelperProcess(pid: pid, name: name, cpu: cpu, memory: rssKB * 1024))
        }
        return samples
    }

    static func parseTopPower(_ output: String) -> [(pid: Int32, power: Double)] {
        let lines = output.components(separatedBy: "\n")
        guard let headerIndex = lines.firstIndex(where: { $0.contains("PID") && $0.contains("POWER") }) else {
            return []
        }
        var result: [(pid: Int32, power: Double)] = []
        for line in lines[(headerIndex + 1)...] {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2,
                  let pid = Int32(parts[0]),
                  let power = Double(parts[parts.count - 1]),
                  power > 0.05 else { continue }
            result.append((pid: pid, power: power))
        }
        return result
    }

    static func parseIPConfig(_ output: String) -> HelperNetworkDetails? {
        var values: [String: String] = [:]
        for line in output.components(separatedBy: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            values[key] = value
        }
        guard !values.isEmpty else { return nil }
        var ssid = values["SSID"]
        if let value = ssid, value.isEmpty || value.contains("redacted") {
            ssid = nil
        }
        let security = values["Security"] ?? ""
        let type = values["InterfaceType"] ?? ""
        let active = (values["LinkStatusActive"] ?? "").uppercased() == "TRUE"
        let connected = active || ssid != nil || !security.isEmpty
        return HelperNetworkDetails(ssid: ssid, interfaceType: type, security: security, isConnected: connected)
    }

    static func parseVPN(_ output: String) -> String? {
        for line in output.components(separatedBy: "\n") where line.contains("(Connected)") {
            let parts = line.components(separatedBy: "\"")
            if parts.count >= 2 { return parts[1] }
        }
        return nil
    }

    static func parseNetworkQuality(_ data: Data) -> HelperSpeedTestResult? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let dl = (json["dl_throughput"] as? NSNumber)?.doubleValue ?? 0
        let ul = (json["ul_throughput"] as? NSNumber)?.doubleValue ?? 0
        guard dl > 0 || ul > 0 else { return nil }
        return HelperSpeedTestResult(downloadMbps: dl / 1_000_000, uploadMbps: ul / 1_000_000, date: Date())
    }

    static func parseBluetooth(_ output: String) -> [HelperBluetoothDevice] {
        var devices: [HelperBluetoothDevice] = []
        var connected: Bool?
        var currentName: String?
        var currentBatteries: [String: Int] = [:]

        func flush() {
            guard let name = currentName, let connected else { return }
            devices.append(HelperBluetoothDevice(
                id: "\(connected ? "connected" : "paired")-\(name)",
                name: name,
                connected: connected,
                batteries: currentBatteries
            ))
            currentName = nil
            currentBatteries = [:]
        }

        for rawLine in output.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let indent = rawLine.prefix { $0 == " " }.count
            if indent <= 6 && trimmed == "Connected:" {
                flush()
                connected = true
                continue
            }
            if indent <= 6 && trimmed == "Not Connected:" {
                flush()
                connected = false
                continue
            }
            guard connected != nil else { continue }
            if indent == 10 && trimmed.hasSuffix(":") {
                flush()
                currentName = String(trimmed.dropLast())
                continue
            }
            guard currentName != nil, let percent = batteryPercent(in: trimmed) else { continue }
            let lower = trimmed.lowercased()
            let key: String
            if lower.contains("case battery") {
                key = "充电盒"
            } else if lower.contains("left battery") {
                key = "左耳"
            } else if lower.contains("right battery") {
                key = "右耳"
            } else {
                key = "电量"
            }
            currentBatteries[key] = percent
        }
        flush()
        return devices.filter { $0.connected || !$0.batteries.isEmpty }
    }

    private static func batteryPercent(in line: String) -> Int? {
        guard line.range(of: "battery", options: .caseInsensitive) != nil else { return nil }
        if let range = line.range(of: #"(\d{1,3})\s*%"#, options: .regularExpression) {
            let digits = line[range].filter(\.isNumber)
            if let value = Int(digits), value <= 100 { return value }
        }
        if let range = line.range(of: #"=\s*(\d{1,3})"#, options: .regularExpression) {
            let digits = line[range].filter(\.isNumber)
            if let value = Int(digits), value <= 100 { return value }
        }
        return nil
    }

    /// 按 CleanMyMac 规则排序设备：低电量（<20%）优先并置顶，其次已连接设备与最近设备
    static func orderedDevices(_ devices: [HelperBluetoothDevice]) -> [HelperBluetoothDevice] {
        devices.sorted { lhs, rhs in
            let lhsLow = (lhs.lowestBattery ?? 100) < 20
            let rhsLow = (rhs.lowestBattery ?? 100) < 20
            if lhsLow != rhsLow { return lhsLow }
            if lhs.connected != rhs.connected { return lhs.connected }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

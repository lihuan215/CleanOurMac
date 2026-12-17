import Foundation
import IOKit

/// 内置 NVMe SSD 的健康信息（对齐 CleanMyMac Storage 监控器的口径）
struct DiskHealthInfo: Equatable {
    enum Status: Equatable {
        case normal
        case warning
        case critical

        var title: String {
            switch self {
            case .normal: return L("正常")
            case .warning: return L("警告")
            case .critical: return L("严重")
            }
        }
    }

    let model: String
    let serial: String
    let firmware: String
    let temperatureC: Double?
    let percentageUsed: Int
    let availableSpare: Int
    let spareThreshold: Int
    let criticalWarning: Int
    let bytesWritten: Int64
    let bytesRead: Int64
    let powerOnHours: Int64
    let powerCycles: Int64
    let unsafeShutdowns: Int64
    let mediaErrors: Int64

    /// 剩余寿命百分比（100 - 控制器报告的已用寿命）
    var remainingLife: Int {
        max(0, min(100, 100 - percentageUsed))
    }

    /// 70–100 正常、低于 70 警告；SMART 进入严重状态或备用块低于阈值时判定严重
    var status: Status {
        if criticalWarning != 0 { return .critical }
        if spareThreshold > 0 && availableSpare < spareThreshold { return .critical }
        if remainingLife < 70 { return .warning }
        return .normal
    }
}

/// 单条 HID 温度传感器读数
struct HIDSensorSample: Equatable {
    let name: String
    let value: Double
}

/// CPU 温度汇总（摄氏度）
struct CPUTemperatureReading: Equatable {
    let average: Double
    let hottest: Double
    let sensorCount: Int
}

/// 系统热压力（来自 ProcessInfo，公开 API）
enum ThermalPressure: String, Equatable {
    case nominal
    case fair
    case serious
    case critical

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }

    var title: String {
        switch self {
        case .nominal: return L("正常")
        case .fair: return L("偏高")
        case .serious: return L("严重")
        case .critical: return L("危急")
        }
    }
}

/// 硬件诊断快照：磁盘健康 + CPU/电池温度 + 热压力
struct HardwareSnapshot: Equatable {
    var diskHealth: DiskHealthInfo?
    var cpuTemperature: CPUTemperatureReading?
    var batteryTemperature: Double?
    var thermalPressure: ThermalPressure
}

/// 可回收内存释放结果（内核只报告成功与否，不返回释放字节数）
struct MemoryPurgeOutcome: Equatable {
    let success: Bool
    let message: String
}

/// 原生硬件探针：全部在本进程内直接读取 IOKit，不依赖外部工具或已安装的第三方应用
enum HardwareMonitor {
    // MARK: - 磁盘健康

    static func readDiskHealth() -> DiskHealthInfo? {
        var raw = COMNVMeHealth()
        guard com_read_nvme_health(&raw) == 0, raw.ok != 0 else { return nil }
        let temperature = raw.temperatureC > 0 && raw.temperatureC < 200 ? raw.temperatureC : nil
        return DiskHealthInfo(
            model: cString(raw.model),
            serial: cString(raw.serial),
            firmware: cString(raw.firmware),
            temperatureC: temperature,
            percentageUsed: Int(raw.percentageUsed),
            availableSpare: Int(raw.availableSpare),
            spareThreshold: Int(raw.spareThreshold),
            criticalWarning: Int(raw.criticalWarning),
            bytesWritten: Int64(raw.bytesWritten),
            bytesRead: Int64(raw.bytesRead),
            powerOnHours: Int64(raw.powerOnHours),
            powerCycles: Int64(raw.powerCycles),
            unsafeShutdowns: Int64(raw.unsafeShutdowns),
            mediaErrors: Int64(raw.mediaErrors)
        )
    }

    // MARK: - 温度

    static func readHIDSensors() -> [HIDSensorSample] {
        let maxCount = 256
        var buffer = [COMHIDSensor](repeating: COMHIDSensor(), count: maxCount)
        let count = Int(com_read_hid_temperature_sensors(&buffer, Int32(maxCount)))
        guard count > 0 else { return [] }
        return buffer.prefix(min(count, maxCount)).map {
            HIDSensorSample(name: cString($0.name), value: $0.value)
        }
    }

    /// 从传感器列表中挑选 CPU 相关温度并求平均值/最高值。
    /// 兼容两类 Apple Silicon 命名：当前机型的 `PMU tdie*`，以及 Stats 使用的 `pACC/eACC MTR Temp`。
    static func cpuTemperature(from samples: [HIDSensorSample]) -> CPUTemperatureReading? {
        let valid = samples.filter { $0.value > 0 && $0.value < 110 }
        func pick(_ predicates: [(String) -> Bool]) -> [Double] {
            valid.filter { sample in
                let lower = sample.name.lowercased()
                return predicates.contains { $0(lower) }
            }.map(\.value)
        }

        var values = pick([{ $0.contains("tdie") }])
        if values.isEmpty {
            values = pick([{ $0.hasPrefix("pacc mtr temp") }, { $0.hasPrefix("eacc mtr temp") }])
        }
        if values.isEmpty {
            values = pick([{ $0.hasPrefix("soc mtr temp") }])
        }
        guard let hottest = values.max() else { return nil }
        let average = values.reduce(0, +) / Double(values.count)
        return CPUTemperatureReading(average: average, hottest: hottest, sensorCount: values.count)
    }

    static func readCPUTemperature() -> CPUTemperatureReading? {
        cpuTemperature(from: readHIDSensors())
    }

    /// 对齐 MacSai（BSD-3）的归一化规则：毫摄氏度、十分之一摄氏度和摄氏度三种编码
    static func normalizedBatteryTemperature(_ raw: Double) -> Double? {
        guard raw.isFinite else { return nil }
        let celsius: Double
        if raw >= 1_000 {
            celsius = raw / 100
        } else if raw > 120 {
            celsius = raw / 10
        } else {
            celsius = raw
        }
        guard celsius > 0, celsius <= 120 else { return nil }
        return celsius
    }

    /// BatteryData 里的温度固定以百分之一摄氏度表示（例如 3559 → 35.59°C）
    static func batteryDataTemperature(_ raw: Double) -> Double? {
        guard raw.isFinite else { return nil }
        let celsius = raw / 100
        guard celsius > 0, celsius <= 120 else { return nil }
        return celsius
    }

    static func readBatteryTemperature() -> Double? {
        if let fromRegistry = readIORegistryBatteryTemperature() {
            return fromRegistry
        }
        // 兜底：Apple Silicon HID 传感器里的 gas gauge battery 同样提供电池温度
        for sample in readHIDSensors() where sample.name.lowercased().contains("gas gauge") {
            if let value = normalizedBatteryTemperature(sample.value) {
                return value
            }
        }
        return nil
    }

    private static func readIORegistryBatteryTemperature() -> Double? {
        for className in ["AppleSmartBattery", "AppleSmartBatteryPack"] {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(className))
            guard service != 0 else { continue }
            defer { IOObjectRelease(service) }

            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue()
            }

            for key in ["Temperature", "VirtualTemperature"] {
                if let number = property(key) as? NSNumber,
                   let celsius = normalizedBatteryTemperature(number.doubleValue) {
                    return celsius
                }
            }
            if let batteryData = property("BatteryData") as? [String: Any] {
                for key in ["Temperature", "VirtualTemperature"] {
                    if let number = batteryData[key] as? NSNumber,
                       let celsius = batteryDataTemperature(number.doubleValue) {
                        return celsius
                    }
                }
            }
        }
        return nil
    }

    // MARK: - 汇总

    static func readSnapshot() -> HardwareSnapshot {
        HardwareSnapshot(
            diskHealth: readDiskHealth(),
            cpuTemperature: readCPUTemperature(),
            batteryTemperature: readBatteryTemperature(),
            thermalPressure: ThermalPressure(ProcessInfo.processInfo.thermalState)
        )
    }

    static func resetHIDSensors() {
        com_reset_hid_sensors()
    }

    // MARK: - 可回收内存释放

    static func purgePurgeableMemory() -> MemoryPurgeOutcome {
        let result = com_purge_purgable_memory()
        if result == 0 {
            return MemoryPurgeOutcome(success: true, message: L("已请求系统释放可回收内存"))
        }
        return MemoryPurgeOutcome(success: false, message: L("释放失败（错误码 {0}）", [String(describing: result)]))
    }

    // MARK: - C 字符串转换

    private static func cString<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let end = bytes.firstIndex(of: 0) ?? bytes.count
            return String(bytes: bytes[..<end], encoding: .utf8) ?? ""
        }
    }
}

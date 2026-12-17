import XCTest
@testable import CleanOurMac

final class HardwareDiagnosticsTests: XCTestCase {
    private func makeDisk(
        percentageUsed: Int = 5,
        availableSpare: Int = 100,
        spareThreshold: Int = 99,
        criticalWarning: Int = 0
    ) -> DiskHealthInfo {
        DiskHealthInfo(
            model: "APPLE SSD",
            serial: "TEST",
            firmware: "1.0",
            temperatureC: 45,
            percentageUsed: percentageUsed,
            availableSpare: availableSpare,
            spareThreshold: spareThreshold,
            criticalWarning: criticalWarning,
            bytesWritten: 0,
            bytesRead: 0,
            powerOnHours: 0,
            powerCycles: 0,
            unsafeShutdowns: 0,
            mediaErrors: 0
        )
    }

    func testDiskHealthNormalAtSeventyPercentRemaining() {
        let disk = makeDisk(percentageUsed: 30)
        XCTAssertEqual(disk.remainingLife, 70)
        XCTAssertEqual(disk.status, .normal)
    }

    func testDiskHealthWarningBelowSeventyPercentRemaining() {
        let disk = makeDisk(percentageUsed: 31)
        XCTAssertEqual(disk.remainingLife, 69)
        XCTAssertEqual(disk.status, .warning)
    }

    func testDiskHealthCriticalOnSmartWarning() {
        XCTAssertEqual(makeDisk(criticalWarning: 1).status, .critical)
    }

    func testDiskHealthCriticalWhenSpareBelowThreshold() {
        XCTAssertEqual(makeDisk(availableSpare: 50, spareThreshold: 99).status, .critical)
    }

    func testRemainingLifeClampsToZero() {
        XCTAssertEqual(makeDisk(percentageUsed: 120).remainingLife, 0)
    }

    func testCPUTemperatureUsesPMUDieSensors() {
        let samples = [
            HIDSensorSample(name: "PMU tdie1", value: 50),
            HIDSensorSample(name: "PMU2 tdie2", value: 54),
            HIDSensorSample(name: "PMU tdev1", value: 40),
            HIDSensorSample(name: "gas gauge battery", value: 35.7),
            HIDSensorSample(name: "als-temp", value: -999),
            HIDSensorSample(name: "PMU tdie3", value: 0),
            HIDSensorSample(name: "PMU tdie4", value: 150)
        ]
        let reading = HardwareMonitor.cpuTemperature(from: samples)
        XCTAssertEqual(reading?.sensorCount, 2)
        XCTAssertEqual(reading?.average ?? 0, 52, accuracy: 0.001)
        XCTAssertEqual(reading?.hottest ?? 0, 54, accuracy: 0.001)
    }

    func testCPUTemperatureFallsBackToAccMTRSensors() {
        let samples = [
            HIDSensorSample(name: "pACC MTR Temp Sensor0", value: 60),
            HIDSensorSample(name: "eACC MTR Temp Sensor1", value: 40)
        ]
        let reading = HardwareMonitor.cpuTemperature(from: samples)
        XCTAssertEqual(reading?.sensorCount, 2)
        XCTAssertEqual(reading?.average ?? 0, 50, accuracy: 0.001)
        XCTAssertEqual(reading?.hottest ?? 0, 60, accuracy: 0.001)
    }

    func testCPUTemperatureNilWhenNoValidSensors() {
        let samples = [
            HIDSensorSample(name: "PMU tdie1", value: -1),
            HIDSensorSample(name: "NAND CH0 temp", value: 46)
        ]
        XCTAssertNil(HardwareMonitor.cpuTemperature(from: samples))
    }

    func testBatteryTemperatureNormalization() {
        XCTAssertEqual(HardwareMonitor.normalizedBatteryTemperature(3559) ?? 0, 35.59, accuracy: 0.001)
        XCTAssertEqual(HardwareMonitor.normalizedBatteryTemperature(355) ?? 0, 35.5, accuracy: 0.001)
        XCTAssertEqual(HardwareMonitor.normalizedBatteryTemperature(35.5) ?? 0, 35.5, accuracy: 0.001)
        XCTAssertEqual(HardwareMonitor.normalizedBatteryTemperature(800) ?? 0, 80, accuracy: 0.001)
        XCTAssertEqual(HardwareMonitor.batteryDataTemperature(800) ?? 0, 8, accuracy: 0.001)
        XCTAssertNil(HardwareMonitor.normalizedBatteryTemperature(0))
        XCTAssertNil(HardwareMonitor.normalizedBatteryTemperature(-5))
        XCTAssertNil(HardwareMonitor.normalizedBatteryTemperature(.nan))
    }

    func testThermalPressureFromProcessInfoState() {
        XCTAssertEqual(ThermalPressure(.nominal), .nominal)
        XCTAssertEqual(ThermalPressure(.serious), .serious)
    }
}

final class MenuBarInstancePolicyTests: XCTestCase {
    func testOldestInstanceWins() {
        let older = MenuBarInstance(pid: 200, launchDate: Date(timeIntervalSince1970: 100))
        let newer = MenuBarInstance(pid: 100, launchDate: Date(timeIntervalSince1970: 200))
        XCTAssertFalse(MenuBarInstancePolicy.shouldExitAsDuplicate(
            selfPID: older.pid, selfLaunchDate: older.launchDate, siblings: [newer]))
        XCTAssertTrue(MenuBarInstancePolicy.shouldExitAsDuplicate(
            selfPID: newer.pid, selfLaunchDate: newer.launchDate, siblings: [older]))
    }

    func testMissingLaunchDateLoses() {
        let known = MenuBarInstance(pid: 999, launchDate: Date(timeIntervalSince1970: 100))
        let unknown = MenuBarInstance(pid: 1, launchDate: nil)
        XCTAssertTrue(MenuBarInstancePolicy.shouldExitAsDuplicate(
            selfPID: unknown.pid, selfLaunchDate: nil, siblings: [known]))
        XCTAssertFalse(MenuBarInstancePolicy.shouldExitAsDuplicate(
            selfPID: known.pid, selfLaunchDate: known.launchDate, siblings: [unknown]))
    }

    func testLowestPIDWinsWhenDatesEqualOrUnknown() {
        let a = MenuBarInstance(pid: 50, launchDate: nil)
        let b = MenuBarInstance(pid: 80, launchDate: nil)
        XCTAssertFalse(MenuBarInstancePolicy.shouldExitAsDuplicate(selfPID: 50, selfLaunchDate: nil, siblings: [b]))
        XCTAssertTrue(MenuBarInstancePolicy.shouldExitAsDuplicate(selfPID: 80, selfLaunchDate: nil, siblings: [a]))
    }

    func testNoSiblingsNeverExits() {
        XCTAssertFalse(MenuBarInstancePolicy.shouldExitAsDuplicate(selfPID: 1, selfLaunchDate: nil, siblings: []))
    }
}

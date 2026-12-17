import XCTest
@testable import CleanOurMac

/// 校验双语资源确实打进 App 并且可以按语言取到对应文案
final class LocalizationTests: XCTestCase {
    private func languageBundle(_ language: String) -> Bundle? {
        guard let path = Bundle.main.path(forResource: language, ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }

    func testEnglishStrings() throws {
        let en = try XCTUnwrap(languageBundle("en"), "缺少 en.lproj")
        XCTAssertEqual(
            en.localizedString(forKey: "计划清理已关闭", value: nil, table: "Localizable"),
            "Scheduled cleanup is off"
        )
        XCTAssertEqual(
            en.localizedString(forKey: "系统垃圾", value: nil, table: "Localizable"),
            "System Junk"
        )
        XCTAssertEqual(
            en.localizedString(forKey: "已释放 {0}", value: nil, table: "Localizable"),
            "Freed {0}"
        )
        XCTAssertEqual(
            en.localizedString(forKey: "计划清理需要重新安装", value: nil, table: "Localizable"),
            "Scheduled Cleanup Needs Reinstall"
        )
    }

    func testChineseStrings() throws {
        let zh = try XCTUnwrap(languageBundle("zh-Hans"), "缺少 zh-Hans.lproj")
        XCTAssertEqual(
            zh.localizedString(forKey: "计划清理已关闭", value: nil, table: "Localizable"),
            "计划清理已关闭"
        )
    }

    func testInfoPlistPermissionDescription() throws {
        let en = try XCTUnwrap(languageBundle("en"))
        let value = en.localizedString(forKey: "NSAppleEventsUsageDescription", value: nil, table: "InfoPlist")
        XCTAssertTrue(value.contains("System Events"))
    }
}

@MainActor
final class CleanSchedulerLocationTests: XCTestCase {
    func testInstalledLocationRequiresApplications() {
        XCTAssertTrue(CleanScheduler.isInstalledLocation("/Applications/CleanOurMac.app"))
        XCTAssertFalse(CleanScheduler.isInstalledLocation("/Users/someone/Downloads/CleanOurMac.app"))
        XCTAssertFalse(CleanScheduler.isInstalledLocation("/Applications/Other.app"))
        XCTAssertEqual(
            CleanScheduler.installedExecutablePath,
            "/Applications/CleanOurMac.app/Contents/MacOS/CleanOurMac"
        )
    }
}

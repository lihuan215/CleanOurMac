import XCTest
@testable import CleanOurMac

/// 删除安全边界的回归测试：任何一条失败都意味着可能误删用户数据
final class DeletionGuardTests: XCTestCase {
    private let home = NSHomeDirectory()

    private func authorize(_ path: String) -> (url: URL?, reason: String?) {
        DeletionGuard.authorize(URL(fileURLWithPath: path))
    }

    private func assertAllowed(_ path: String, file: StaticString = #filePath, line: UInt = #line) {
        let verdict = authorize(path)
        XCTAssertNotNil(verdict.url, "应当允许删除：\(path)，原因：\(verdict.reason ?? "-")", file: file, line: line)
        XCTAssertNil(verdict.reason, file: file, line: line)
    }

    private func assertRejected(_ path: String, file: StaticString = #filePath, line: UInt = #line) {
        let verdict = authorize(path)
        XCTAssertNil(verdict.url, "不应允许删除：\(path)", file: file, line: line)
        XCTAssertNotNil(verdict.reason, file: file, line: line)
    }

    // MARK: - 允许的情况

    func testAllowsChildOfWhitelistedDirectory() {
        assertAllowed(home + "/Library/Caches/com.cleanourmac.tests.sample")
        assertAllowed(home + "/Library/Logs/CleanOurMacTest")
        assertAllowed(home + "/Downloads/安装包.dmg")
        assertAllowed("/Library/Caches/com.cleanourmac.tests")
    }

    func testAllowsTrailingSlash() {
        assertAllowed(home + "/Library/Caches/com.cleanourmac.tests.sample/")
    }

    func testAllowsNestedPathInsideContainer() {
        assertAllowed(home + "/Library/Containers/com.example.thirdparty/Data/Library/Caches")
    }

    func testAllowsExactCachePath() {
        assertAllowed(home + "/Library/Developer/Xcode/ModuleCache.noindex")
        assertAllowed(home + "/Library/Developer/Xcode/ModuleCache.noindex/ABCDEF")
    }

    func testAllowsExpandedLeftoverLocations() {
        assertAllowed(home + "/Library/QuickLook/com.example.plugin")
        assertAllowed(home + "/Library/PreferencePanes/com.example.prefPane")
        assertAllowed("/Library/Extensions/com.example.kext")
        assertAllowed("/private/var/db/receipts/com.example.pkg.bom")
        assertAllowed("/Library/PrivilegedHelperTools/com.example.helper")
    }

    // MARK: - 白名单目录本身

    func testRejectsWhitelistedRootItself() {
        assertRejected(home + "/Library/Caches")
        assertRejected(home + "/Downloads")
        assertRejected("/Applications")
    }

    func testRejectsHomeAndRoot() {
        assertRejected(home)
        assertRejected("/")
    }

    // MARK: - 路径形态异常

    func testRejectsParentTraversal() {
        assertRejected(home + "/Library/Caches/../Documents/重要文件")
        assertRejected(home + "/Library/Caches/../../Documents/x")
    }

    func testRejectsCurrentDirectorySegment() {
        assertRejected(home + "/Library/Caches/./x")
    }

    func testRejectsDoubleSlash() {
        assertRejected(home + "//Library/Caches/x")
    }

    func testRejectsControlCharacters() {
        assertRejected(home + "/Library/Caches/x\u{7F}y")
        assertRejected(home + "/Library/Caches/x\u{1F}y")
    }

    func testRejectsRelativePath() {
        // 相对路径必须用 URL(string:) 构造，URL(fileURLWithPath:) 会自动补成绝对路径
        let verdict = DeletionGuard.authorize(URL(string: "Library/Caches/x")!)
        XCTAssertNil(verdict.url)
    }

    // MARK: - 受保护路径

    func testRejectsSystemPaths() {
        assertRejected("/etc/passwd")
        assertRejected("/usr/local/bin/foo")
        assertRejected("/System/Library/Caches/x")
    }

    func testRejectsProtectedPathsInsideWhitelist() {
        assertRejected(home + "/Library/Preferences/SystemConfiguration/preferences.plist")
        assertRejected(home + "/Library/Application Support/MobileSync")
        assertRejected(home + "/Library/Application Support/MobileSync/Backup")
        assertRejected(home + "/Library/Developer/Xcode/DerivedData")
        assertRejected(home + "/Library/PrivacyAllowlist/entry.plist")
        // 单份 iOS 备份属于规则允许清理的内容，必须仍然可以删
        assertAllowed(home + "/Library/Application Support/MobileSync/Backup/00008110-001A2C3D4E5F")
    }

    func testRejectsAppleContainerRoots() {
        assertRejected(home + "/Library/Containers/com.apple.Safari")
        assertRejected(home + "/Library/Group Containers/group.com.apple.notes")
        // 容器内部的具体缓存按设计仍可清理
        assertAllowed(home + "/Library/Containers/com.apple.Safari/Data/Library/Caches")
    }

    func testRejectsOutsideWhitelist() {
        assertRejected(home + "/.ssh/id_rsa")
        assertRejected(home + "/.config/secret.json")
        assertRejected("/Users/Shared/x")
    }

    func testAllowsOrdinaryHomeFiles() {
        assertAllowed(home + "/Desktop/截图.png")
        assertAllowed(home + "/Documents/工作.txt")
        assertAllowed(home + "/Pictures/photo.jpg")
        assertAllowed(home + "/Movies/video.mov")
        assertAllowed(home + "/Music/song.mp3")
        assertAllowed(home + "/Projects/app.swift")
        // 目录本身仍受保护，只能删其子项
        assertRejected(home + "/Desktop")
        assertRejected(home + "/Documents")
    }

    func testAllowsPrivacyAndMailFiles() {
        assertAllowed(home + "/Library/Safari/History.db")
        assertAllowed(home + "/Library/Safari/Downloads.plist")
        assertAllowed(home + "/Library/Mail/V10/MailData/Attachments/x/1/2/photo.jpg")
        assertRejected(home + "/Library/Safari")
        assertRejected(home + "/Library/Mail")
    }

    func testRejectsMediaLibraries() {
        assertRejected(home + "/Pictures/Photos Library.photoslibrary/originals/a.jpg")
        assertRejected(home + "/Music/Music/Media/Music/song.m4a")
    }

    // MARK: - 符号链接逃逸

    func testRejectsSymlinkEscape() throws {
        let link = URL(fileURLWithPath: home + "/Library/Caches/cleanourmac-test-escape-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/private/etc"))
        defer { try? FileManager.default.removeItem(at: link) }

        // 父目录解析到 /private/etc，不在白名单内
        assertRejected(link.path + "/hosts")
    }

    // MARK: - 登录项

    func testLaunchdPlistConstraints() {
        let ok = DeletionGuard.authorizeLaunchdPlist(
            URL(fileURLWithPath: home + "/Library/LaunchAgents/com.example.agent.plist")
        )
        XCTAssertNotNil(ok.url)

        let nested = DeletionGuard.authorizeLaunchdPlist(
            URL(fileURLWithPath: home + "/Library/LaunchAgents/sub/com.example.agent.plist")
        )
        XCTAssertNil(nested.url)

        let wrongExtension = DeletionGuard.authorizeLaunchdPlist(
            URL(fileURLWithPath: home + "/Library/LaunchAgents/com.example.agent.txt")
        )
        XCTAssertNil(wrongExtension.url)

        let wrongDirectory = DeletionGuard.authorizeLaunchdPlist(
            URL(fileURLWithPath: home + "/Library/Caches/com.example.agent.plist")
        )
        XCTAssertNil(wrongDirectory.url)
    }
}

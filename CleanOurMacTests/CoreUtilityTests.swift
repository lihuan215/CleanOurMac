import XCTest
@testable import CleanOurMac

final class VersionCompareTests: XCTestCase {
    func testNumericSegments() {
        XCTAssertTrue(VersionCompare.isNewer("1.10", than: "1.9"))
        XCTAssertFalse(VersionCompare.isNewer("1.9", than: "1.10"))
        XCTAssertTrue(VersionCompare.isNewer("2.0.1", than: "2.0"))
        XCTAssertFalse(VersionCompare.isNewer("2.0", than: "2.0.0"))
    }

    func testEqualVersions() {
        XCTAssertEqual(VersionCompare.compare("1.0.0", "1.0"), .orderedSame)
        XCTAssertEqual(VersionCompare.compare("3.2.1", "3.2.1"), .orderedSame)
    }

    func testHandlesSuffixAndEmpty() {
        XCTAssertTrue(VersionCompare.isNewer("1.2.3-beta2", than: "1.2.2"))
        XCTAssertTrue(VersionCompare.isNewer("1.0", than: ""))
        XCTAssertFalse(VersionCompare.isNewer("", than: ""))
    }
}

final class AppConfigTests: XCTestCase {
    func testSparkleConfigurationPresent() {
        let info = Bundle.main.infoDictionary
        XCTAssertEqual(info?["SUPublicEDKey"] as? String, "XW/0y0KMJpZsEWhzb9ZaO5e+1OtzzTt5sR991Oce/a8=")
        let feed = info?["SUFeedURL"] as? String ?? ""
        XCTAssertTrue(feed.hasPrefix("https://"), "SUFeedURL 应为 HTTPS 地址：\(feed)")
        XCTAssertEqual(info?["SUEnableAutomaticChecks"] as? Bool, true)
    }
}

final class AppIdentityTests: XCTestCase {
    func testStrippingTrailingDigits() {
        XCTAssertEqual(AppIdentity.strippingTrailingDigits("Bartender 6"), "Bartender")
        XCTAssertEqual(AppIdentity.strippingTrailingDigits("Firefox 120.0"), "Firefox")
        XCTAssertEqual(AppIdentity.strippingTrailingDigits("Rectangle"), "Rectangle")
    }

    func testVendorExtraction() {
        XCTAssertEqual(AppIdentity.vendor(from: "com.knollsoft.Rectangle"), "knollsoft")
        XCTAssertNil(AppIdentity.vendor(from: "com.apple.Safari"))
        XCTAssertNil(AppIdentity.vendor(from: "io.sentry"))
    }

    func testTeamPrefixSplit() {
        let parsed = AppIdentity.splitTeamPrefix("88L2Q4487U.com.tencent.WeWorkMac")
        XCTAssertEqual(parsed.teamID, "88L2Q4487U")
        XCTAssertEqual(parsed.key, "com.tencent.WeWorkMac")
        let plain = AppIdentity.splitTeamPrefix("com.tencent.qq")
        XCTAssertNil(plain.teamID)
        XCTAssertEqual(plain.key, "com.tencent.qq")
    }
}

final class TreemapAndSpaceTests: XCTestCase {
    func testTreemapFillsRectWithoutOverlap() {
        let weights: [CGFloat] = [555.7, 402.9, 191.9, 146.8, 102.8, 29.4, 26.2, 23.1, 8.4, 6.3]
        let rect = CGRect(x: 0, y: 0, width: 504, height: 472)
        let rects = TreemapLayout.layout(weights: weights, in: rect)
        XCTAssertEqual(rects.count, weights.count)
        let sum = weights.reduce(0, +)
        var area: CGFloat = 0
        for (index, r) in rects.enumerated() {
            XCTAssertGreaterThan(r.width, 0)
            XCTAssertGreaterThan(r.height, 0)
            XCTAssertTrue(rect.insetBy(dx: -0.01, dy: -0.01).contains(r))
            let expected = rect.width * rect.height * weights[index] / sum
            XCTAssertEqual(r.width * r.height, expected, accuracy: 1.0)
            area += r.width * r.height
        }
        XCTAssertEqual(area, rect.width * rect.height, accuracy: 2.0)
        for i in 0..<rects.count {
            for j in (i + 1)..<rects.count {
                XCTAssertFalse(rects[i].insetBy(dx: 0.05, dy: 0.05)
                    .intersects(rects[j].insetBy(dx: 0.05, dy: 0.05)))
            }
        }
    }

    func testSpaceMeasureTotalsForNestedDirectories() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("CleanOurMacSpaceTest-\(UUID().uuidString)")
        let nested = root.appendingPathComponent("Movies")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data(repeating: 0xAB, count: 8192).write(to: nested.appendingPathComponent("clip.bin"))
        try Data(repeating: 0xCD, count: 4096).write(to: root.appendingPathComponent("note.txt"))

        let snap = SpaceScanner.measure(root: root, progress: { _ in })
        let key = SpaceScanner.canonical(root).path
        XCTAssertGreaterThan(snap.total, 0)
        XCTAssertEqual(snap.total, snap.totals[key])
        let children = SpaceScanner.children(of: root, in: snap)
        XCTAssertEqual(children.reduce(0) { $0 + $1.size }, snap.total)
    }

    func testSpaceFolderCompositionAndSmartSkip() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("CleanOurMacComposition-\(UUID().uuidString)")
        let videos = root.appendingPathComponent("Movies")
        let docs = root.appendingPathComponent("Docs")
        let noise = root.appendingPathComponent("node_modules")
        let hidden = root.appendingPathComponent(".hidden")
        for dir in [videos, docs, noise, hidden] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }
        try Data(repeating: 0x01, count: 10_000).write(to: videos.appendingPathComponent("a.mp4"))
        try Data(repeating: 0x02, count: 6_000).write(to: docs.appendingPathComponent("b.pdf"))
        try Data(repeating: 0x03, count: 8_000).write(to: noise.appendingPathComponent("big.js"))
        try Data(repeating: 0x04, count: 8_000).write(to: hidden.appendingPathComponent("secret.bin"))

        let skipped = SpaceScanner.measure(root: root, options: SpaceScanOptions(skipNoise: true), progress: { _ in })
        let key = SpaceScanner.canonical(root).path
        let rootChildren = SpaceScanner.children(of: root, in: skipped)
        XCTAssertEqual(rootChildren.map(\.name).sorted(), ["Docs", "Movies"])
        let movies = try XCTUnwrap(rootChildren.first { $0.name == "Movies" })
        XCTAssertEqual(movies.category, .video)
        XCTAssertGreaterThan(movies.composition[.video] ?? 0, 0)
        XCTAssertGreaterThan(skipped.categoryTotals[key]?[.document] ?? 0, 0)

        let full = SpaceScanner.measure(root: root, options: SpaceScanOptions(skipNoise: false), progress: { _ in })
        XCTAssertGreaterThan(full.total, skipped.total)
    }
}

final class OrphanGroupTests: XCTestCase {
    func testGroupsByKeyAndSumsSize() {
        func residue(_ path: String, key: String, size: Int64) -> OrphanResidue {
            OrphanResidue(url: URL(fileURLWithPath: path), size: size, modified: nil,
                          isDirectory: true, key: key, reason: .bundleID, requiresAdmin: false)
        }
        let list = [
            residue("/tmp/a", key: "com.example.app", size: 100),
            residue("/tmp/b", key: "com.example.app", size: 200),
            residue("/tmp/c", key: "org.other.tool", size: 50)
        ]
        let groups = OrphanScanner.group(list)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first?.key, "com.example.app")
        XCTAssertEqual(groups.first?.totalSize, 300)
        XCTAssertEqual(groups.first?.residues.count, 2)
    }
}

final class OrphanIdentityTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("CleanOurMacOrphan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    func testLiveBundleOwnsDerivedArtifactName() {
        let parsed = OrphanScanner.parseKey("com.google.GoogleUpdater.binarycookies")
        let live = OrphanScanner.InstalledIndex(ids: ["com.google.GoogleUpdater"])
        XCTAssertTrue(live.matches(parsed))

        let gone = OrphanScanner.InstalledIndex(ids: [])
        XCTAssertFalse(gone.matches(parsed))
    }

    func testLaunchServicesLookupUsesOwnerPrefix() {
        let parsed = OrphanScanner.parseKey("com.example.helper.binarycookies")
        var lookedUp: [String] = []
        let live = OrphanScanner.InstalledIndex(ids: [], bundleLookup: { id in
            lookedUp.append(id)
            return id.lowercased() == "com.example.helper"
        })
        XCTAssertTrue(live.matches(parsed))
        XCTAssertTrue(lookedUp.contains("com.example.helper"))
    }

    func testIgnoreRulesMatchDerivedNamesOnDotBoundary() {
        XCTAssertTrue(OrphanScanner.shouldIgnore("com.google.GoogleUpdater.binarycookies"))
        XCTAssertTrue(OrphanScanner.shouldIgnore("com.google.GoogleUpdater.wake"))
        XCTAssertFalse(OrphanScanner.shouldIgnore("com.google.GoogleUpdaterish"))
    }

    func testOrphanWithNoLiveOwnerStillReported() {
        let parsed = OrphanScanner.parseKey("com.vendor.gone.binarycookies")
        XCTAssertFalse(OrphanScanner.shouldIgnore(parsed.key))
        let live = OrphanScanner.InstalledIndex(ids: ["com.vendor.other"])
        XCTAssertFalse(live.matches(parsed))
    }

    func testLiveLaunchdServiceContributesIDsAndAppBundle() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let app = root.appendingPathComponent("TestUpdater.app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true
        )
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.testupdater",
            "CFBundleDisplayName": "TestUpdater",
            "CFBundleExecutable": "TestUpdater"
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let binary = app.appendingPathComponent("Contents/MacOS/TestUpdater")
        try Data("#!/bin/sh\n".utf8).write(to: binary)

        let agents = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": "com.example.testupdater.wake",
            "ProgramArguments": [binary.path, "--wake-all"],
            "AssociatedBundleIdentifiers": ["com.example.testupdater.helper"]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: agents.appendingPathComponent("com.example.testupdater.wake.plist"))

        let services = OrphanScanner.liveLaunchdServices(in: [agents])
        XCTAssertEqual(services.count, 1)
        XCTAssertEqual(services.first?.associatedBundleIDs, ["com.example.testupdater.helper"])
        XCTAssertEqual(services.first?.appURL?.standardizedFileURL.path, app.standardizedFileURL.path)

        let ids = OrphanScanner.InstalledIndex.launchdBundleIDs(in: [agents])
        XCTAssertTrue(ids.contains("com.example.testupdater.helper"))
        XCTAssertTrue(ids.contains("com.example.testupdater"))
        XCTAssertTrue(ids.contains("com.example.testupdater.wake"))
    }

    func testDeadLaunchdProgramIsNotLive() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let agents = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": "com.example.gone.wake",
            "ProgramArguments": [root.appendingPathComponent("Missing.app/Contents/MacOS/Missing").path],
            "AssociatedBundleIdentifiers": ["com.example.gone"]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: agents.appendingPathComponent("com.example.gone.wake.plist"))

        XCTAssertTrue(OrphanScanner.liveLaunchdServices(in: [agents]).isEmpty)
        XCTAssertTrue(OrphanScanner.InstalledIndex.launchdBundleIDs(in: [agents]).isEmpty)
    }
}

final class ScanEngineRuleTests: XCTestCase {
    private func makeRule(paths: [String], kind: ItemKind = .entries) -> ScanRule {
        let pathsJSON = String(data: try! JSONSerialization.data(withJSONObject: paths), encoding: .utf8)!
        let json = """
        [{"id":"test-rule","name":"test","paths":\(pathsJSON),"kind":"\(kind.rawValue)","defaultSelected":false}]
        """
        let rules = try! JSONDecoder().decode([ScanRule].self, from: Data(json.utf8))
        return rules[0]
    }

    func testWildcardMatchesAreEntriesThemselves() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("cleanourmac-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("top-data".utf8).write(to: base.appendingPathComponent("top.txt"))
        try Data("inner-data".utf8).write(to: folder.appendingPathComponent("inner.txt"))

        // 通配路径的匹配项本身就是要清理的条目，而不是再取它们的子项
        let result = await ScanEngine.scanRule(makeRule(paths: [base.path + "/*"]))
        XCTAssertEqual(Set(result.entries.map(\.name)), ["top.txt", "folder"])
        XCTAssertEqual(result.entries.count, 2)
    }

    func testNonWildcardDirectoryTakesFirstLevelChildren() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("cleanourmac-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let container = base.appendingPathComponent("container", isDirectory: true)
        let sub = container.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: container.appendingPathComponent("one.txt"))
        try Data("two".utf8).write(to: sub.appendingPathComponent("two.txt"))

        let result = await ScanEngine.scanRule(makeRule(paths: [container.path]))
        XCTAssertEqual(Set(result.entries.map(\.name)), ["one.txt", "sub"])
        XCTAssertEqual(result.entries.count, 2)
    }
}

final class QuoteTests: XCTestCase {
    func testShellQuoting() {
        XCTAssertEqual(Quote.shell("/tmp/a b"), "'/tmp/a b'")
        XCTAssertEqual(Quote.shell("it's"), "'it'\\''s'")
        // 注入尝试被整体包成字面量，不会跳出引号
        XCTAssertEqual(Quote.shell("'; rm -rf /; '"), "''\\''; rm -rf /; '\\'''")
    }

    func testAppleScriptEscaping() {
        XCTAssertEqual(Quote.appleScript("say \"hi\""), "say \\\"hi\\\"")
        XCTAssertEqual(Quote.appleScript("C:\\tmp"), "C:\\\\tmp")
        XCTAssertEqual(Quote.appleScript("a\nb\rc"), "a\\nb\\rc")
    }
}

final class DuplicateScannerTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("CleanOurMacTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    func testFindsExactDuplicatesOnly() async throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: base) }

        let same = Data(repeating: 0xAB, count: 4096)
        try same.write(to: base.appendingPathComponent("a.bin"))
        try same.write(to: base.appendingPathComponent("b.bin"))
        try Data(repeating: 0xCD, count: 4096).write(to: base.appendingPathComponent("c.bin"))

        let groups = await DuplicateScanner.scan(roots: [base], minSize: 1) { _ in }
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.files.count, 2)
        let names = Set(groups.first?.files.map(\.name) ?? [])
        XCTAssertEqual(names, ["a.bin", "b.bin"])
    }

    func testIgnoresHardLinksOfSameFile() async throws {
        let base = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: base) }

        let original = base.appendingPathComponent("orig.bin")
        let copy = base.appendingPathComponent("copy.bin")
        let hardlink = base.appendingPathComponent("link.bin")
        let data = Data(repeating: 0x5A, count: 4096)
        try data.write(to: original)
        try data.write(to: copy)
        XCTAssertEqual(link(original.path, hardlink.path), 0)

        let groups = await DuplicateScanner.scan(roots: [base], minSize: 1) { _ in }
        XCTAssertEqual(groups.count, 1)
        // 硬链接指向同一 inode，只保留其中一份参与比对：组内应只有 2 个独立文件
        XCTAssertEqual(groups.first?.files.count, 2)
    }
}

final class LoginItemHealthTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("CleanOurMacLoginHealth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func makeExecutable(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func testExistingExecutableIsHealthy() {
        let inspected = LoginItems.inspectProgram("/bin/ls")
        XCTAssertEqual(inspected.cleanPath, "/bin/ls")
        XCTAssertNil(inspected.broken)
    }

    func testMissingAbsoluteProgramIsMissingProgram() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("tool").path
        let inspected = LoginItems.inspectProgram(missing)
        XCTAssertEqual(inspected.cleanPath, missing)
        XCTAssertEqual(inspected.broken, .missingProgram)
    }

    func testNonExecutableFileIsMissingProgram() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("not-executable")
        try Data("text".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        XCTAssertEqual(LoginItems.inspectProgram(file.path).broken, .missingProgram)
    }

    func testMissingHostAppIsMissingApp() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Fake.app", isDirectory: true)
        let binary = app.appendingPathComponent("Contents/MacOS/Fake")
        try makeExecutable(binary)

        let healthy = LoginItems.inspectProgram(binary.path)
        XCTAssertNil(healthy.broken)
        XCTAssertEqual(healthy.hostAppPath, app.path)

        try FileManager.default.removeItem(at: app)
        let removedApp = LoginItems.inspectProgram(binary.path)
        XCTAssertEqual(removedApp.broken, .missingApp)
        XCTAssertEqual(removedApp.hostAppPath, app.path)
    }

    func testMissingExecutableInsideExistingAppIsMissingProgram() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Fake.app", isDirectory: true)
        let binary = app.appendingPathComponent("Contents/MacOS/Fake")
        try makeExecutable(binary)
        try FileManager.default.removeItem(at: binary)

        let inspected = LoginItems.inspectProgram(binary.path)
        XCTAssertEqual(inspected.broken, .missingProgram)
        XCTAssertEqual(inspected.hostAppPath, app.path)
    }

    func testRelativePathAndCommandNameAreNotGuessed() {
        XCTAssertNil(LoginItems.inspectProgram("echo").broken)
        XCTAssertNil(LoginItems.inspectProgram("bin/tool").broken)
        XCTAssertNil(LoginItems.inspectProgram("").broken)
        XCTAssertNil(LoginItems.inspectProgram("   ").broken)
    }

    func testHostAppPathExtractsFirstAppComponent() {
        XCTAssertEqual(
            LoginItems.hostAppPath(in: "/Applications/Foo.app/Contents/Library/LoginItems/Helper.app/Contents/MacOS/Helper"),
            "/Applications/Foo.app"
        )
        XCTAssertEqual(LoginItems.hostAppPath(in: "/Applications/Foo.app/Contents/MacOS/Foo"),
                       "/Applications/Foo.app")
        XCTAssertNil(LoginItems.hostAppPath(in: "/usr/local/bin/tool"))
    }

    func testLoginAppPathExistence() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(LoginItems.inspectLoginApp(path: nil))
        XCTAssertNil(LoginItems.inspectLoginApp(path: ""))
        XCTAssertNil(LoginItems.inspectLoginApp(path: "   "))

        let app = root.appendingPathComponent("Fake.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        XCTAssertNil(LoginItems.inspectLoginApp(path: app.path))

        try FileManager.default.removeItem(at: app)
        XCTAssertEqual(LoginItems.inspectLoginApp(path: app.path), .missingApp)
    }

    func testParseBackgroundTasksMarksMissingTargetsFirst() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let live = root.appendingPathComponent("LiveTask")
        try Data("live".utf8).write(to: live)
        let missing = root.appendingPathComponent("Gone.app/Contents/MacOS/Gone").path

        let output = """
        #1:
        \tUUID: 11111111-1111-1111-1111-111111111111
        \tName: Live Task
        \tType: app (0x2)
        \tDisposition: [enabled, allowed, notified]
        \tURL: \(live.path)
         #2:
        \tUUID: 22222222-2222-2222-2222-222222222222
        \tName: Gone Helper
        \tType: login item (0x4)
        \tDisposition: [disabled, allowed]
        \tURL: \(missing)
        """

        let items = LoginItems.parseBackgroundTasks(output)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?.name, "Gone Helper")
        XCTAssertEqual(items.first?.type, "login item")
        XCTAssertEqual(items.first?.enabled, false)
        XCTAssertEqual(items.first?.targetMissing, true)
        XCTAssertEqual(items.last?.name, "Live Task")
        XCTAssertEqual(items.last?.enabled, true)
        XCTAssertEqual(items.last?.targetMissing, false)
    }

    func testParseBackgroundTasksDecodesFileURL() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let live = root.appendingPathComponent("Task")
        try Data("live".utf8).write(to: live)

        let output = """
        #1:
        \tName: File URL Task
        \tType: agent (0x1)
        \tDisposition: [enabled]
        \tURL: file://\(live.path)
        """

        let items = LoginItems.parseBackgroundTasks(output)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.path, live.path)
        XCTAssertEqual(items.first?.targetMissing, false)
    }

    func testDaemonExecutableOwnedByRootIsNotMissing() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        // 模拟 root 拥有、当前用户无权执行的 0544 特权助手：owner 无执行位、other 有执行位
        let helper = root.appendingPathComponent("clash-verge-service")
        try Data("bin".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o401], ofItemAtPath: helper.path)

        XCTAssertNil(LoginItems.inspectProgram(helper.path, runsAsRoot: true).broken)
        XCTAssertEqual(LoginItems.inspectProgram(helper.path, runsAsRoot: false).broken, .missingProgram)
    }

    func testDirectoryProgramIsMissing() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("not-a-tool", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        XCTAssertEqual(LoginItems.inspectProgram(directory.path, runsAsRoot: true).broken, .missingProgram)
        XCTAssertEqual(LoginItems.inspectProgram(directory.path, runsAsRoot: false).broken, .missingProgram)
    }

    func testParsePackageID() {
        let output = """
        volume: /
        path: /Library/LaunchAgents/com.tendyron.launchd.monitor_CCB.plist

        pkgid: com.tendyron.pkg.CCBUKeyTool
        pkg-version: 1.0
        """
        XCTAssertEqual(LoginItems.parsePackageID(fromFileInfo: output), "com.tendyron.pkg.CCBUKeyTool")
        XCTAssertNil(LoginItems.parsePackageID(fromFileInfo: "volume: /\npath: /tmp/foo\n"))
    }

    func testReceiptAppPathsAndMissingDetection() {
        let files = """
        Applications
        Applications/TendyronTokenApp_CCB.app
        Applications/TendyronTokenApp_CCB.app/Contents
        Applications/TendyronTokenApp_CCB.app/Contents/Info.plist
        Applications/TendyronTokenApp_CCB.app/Contents/PlugIns/TendyronToken_CCB.appex
        Library/LaunchAgents
        Library/LaunchAgents/com.tendyron.launchd.monitor_CCB.plist
        """
        XCTAssertEqual(LoginItems.receiptAppPaths(fromFiles: files), ["/Applications/TendyronTokenApp_CCB.app"])
        XCTAssertEqual(LoginItems.missingReceiptApps(fromFiles: files, exists: { _ in false }),
                       ["/Applications/TendyronTokenApp_CCB.app"])
        XCTAssertEqual(LoginItems.missingReceiptApps(fromFiles: files, exists: { path in
            path == "/Applications/TendyronTokenApp_CCB.app"
        }), [])

        // 应用内置的 Helper.app 不算顶层应用
        let nested = """
        Applications/Foo.app
        Applications/Foo.app/Contents/Library/LoginItems/Helper.app
        """
        XCTAssertEqual(LoginItems.receiptAppPaths(fromFiles: nested), ["/Applications/Foo.app"])

        // 安装包登记多个应用时，只要还有一个存在就不判定为关联应用已删除
        let multi = """
        Applications/A.app
        Applications/B.app
        """
        XCTAssertEqual(LoginItems.missingReceiptApps(fromFiles: multi, exists: { path in
            path == "/Applications/A.app"
        }), [])
        XCTAssertEqual(LoginItems.missingReceiptApps(fromFiles: multi, exists: { _ in false }),
                       ["/Applications/A.app", "/Applications/B.app"])
    }

    func testAssociatedAppMissingLogic() {
        let ids = ["io.github.clash-verge-rev.clash-verge-rev"]
        XCTAssertTrue(LoginItems.associatedAppIsMissing(
            bundleIDs: ids, installedBundleIDs: [], hostAppExists: false
        ))
        XCTAssertFalse(LoginItems.associatedAppIsMissing(
            bundleIDs: ids, installedBundleIDs: [ids[0].uppercased()], hostAppExists: false
        ))
        XCTAssertFalse(LoginItems.associatedAppIsMissing(
            bundleIDs: ids, installedBundleIDs: [], hostAppExists: true
        ))
        XCTAssertFalse(LoginItems.associatedAppIsMissing(
            bundleIDs: [], installedBundleIDs: [], hostAppExists: false
        ))
    }

    func testRemovalCommandQuotesServiceAndPlist() {
        let command = LoginItems.removalCommand(
            domain: "system",
            label: "com.example.daemon",
            plistPath: "/Library/LaunchDaemons/com.example.daemon.plist"
        )
        XCTAssertEqual(
            command,
            "launchctl bootout 'system/com.example.daemon' 2>/dev/null; rm -rf '/Library/LaunchDaemons/com.example.daemon.plist'"
        )

        let agent = LoginItems.removalCommand(
            domain: "gui/501",
            label: "com.example.agent",
            plistPath: "/Library/LaunchAgents/com.example.agent.plist"
        )
        XCTAssertTrue(agent.contains("launchctl bootout 'gui/501/com.example.agent'"))
        XCTAssertTrue(agent.contains("rm -rf '/Library/LaunchAgents/com.example.agent.plist'"))
    }
}

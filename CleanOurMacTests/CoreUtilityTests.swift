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

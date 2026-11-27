import XCTest
@testable import QuickFindCore

final class QuickFindCoreTests: XCTestCase {

    // MARK: - Pinyin Converter Tests

    func testPureASCIIFastPath() {
        let res = PinyinConverter.shared.convert("QuickFind_2026.swift")
        XCTAssertTrue(res.full.isEmpty)
        XCTAssertTrue(res.initials.isEmpty)
    }

    func testChinesePinyinAndInitials() {
        let res = PinyinConverter.shared.convert("2026策划案.xlsx")
        XCTAssertTrue(res.full.contains("cehuaan"))
        XCTAssertTrue(res.initials.contains("cha"))
        XCTAssertTrue(res.initials.contains("2026"))
    }

    func testChinesePinyinHighlightIndices() {
        let indices = PinyinConverter.shared.highlightIndices(in: "2026计划表.xlsx", queryToken: "jh")
        // "2"(0) "0"(1) "2"(2) "6"(3) "计"(4) "划"(5) "表"(6)
        XCTAssertEqual(indices, [4, 5])
    }

    // MARK: - Query Parser Tests

    func testQueryParserOperators() {
        let parsed = QueryParser.parse("2026 .xlsx f:策划 github/quick")
        XCTAssertEqual(parsed.requiredExtensions, ["xlsx"])
        XCTAssertTrue(parsed.onlyFolders)
        XCTAssertEqual(parsed.tokens, [
            .text("2026"),
            .text("策划"),
            .pathFragment("github/quick")
        ])
    }

    func testQueryParserAppAndExt() {
        let parsed = QueryParser.parse("app:wx ext:pdf")
        XCTAssertTrue(parsed.onlyApps)
        XCTAssertEqual(parsed.requiredExtensions, ["pdf"])
        XCTAssertEqual(parsed.tokens, [.text("wx")])
    }

    // MARK: - Search Engine Tests

    func testSearchRankingAndChinesePinyin() {
        let entries: [IndexedEntry] = [
            IndexedEntry(
                path: "/Applications/WeChat.app",
                name: "WeChat.app",
                parentPath: "/Applications",
                extLower: "app",
                isDirectory: true,
                isApplication: true,
                size: 0,
                modifiedAt: 1_700_000_000,
                localizedName: "微信"
            ),
            IndexedEntry(
                path: "/Users/test/Documents/2026计划表.xlsx",
                name: "2026计划表.xlsx",
                parentPath: "/Users/test/Documents",
                extLower: "xlsx",
                isDirectory: false,
                isApplication: false,
                size: 20480,
                modifiedAt: 1_700_000_000
            ),
            IndexedEntry(
                path: "/Users/test/Documents/GitHub/QuickFind/Package.swift",
                name: "Package.swift",
                parentPath: "/Users/test/Documents/GitHub/QuickFind",
                extLower: "swift",
                isDirectory: false,
                isApplication: false,
                size: 1024,
                modifiedAt: 1_700_000_000
            ),
            IndexedEntry(
                path: "/Users/test/Downloads/archive/deep/计划说明.pdf",
                name: "计划说明.pdf",
                parentPath: "/Users/test/Downloads/archive/deep",
                extLower: "pdf",
                isDirectory: false,
                isApplication: false,
                size: 51200,
                modifiedAt: 1_699_000_000
            )
        ]

        let engine = SearchEngine()

        // Localized app search via pinyin initials "wx" -> WeChat (微信)
        let wxResults = engine.search(entries: entries, query: "wx")
        XCTAssertEqual(wxResults.first?.entry.path, "/Applications/WeChat.app")

        // Multi-token Chinese initials + extension filter
        let jhXlsx = engine.search(entries: entries, query: "jhb .xlsx")
        XCTAssertEqual(jhXlsx.count, 1)
        XCTAssertEqual(jhXlsx.first?.entry.name, "2026计划表.xlsx")

        // Path fragment search
        let pathRes = engine.search(entries: entries, query: "quickfind/package")
        XCTAssertEqual(pathRes.first?.entry.name, "Package.swift")

        // Frecency boost lifts secondary item to #1
        let boosted = engine.search(
            entries: entries,
            query: "jh",
            frecencyScores: ["/Users/test/Downloads/archive/deep/计划说明.pdf": 500]
        )
        XCTAssertEqual(boosted.first?.entry.name, "计划说明.pdf")
    }

    func testSearchPerformanceOnLargeCorpus() {
        var entries: [IndexedEntry] = []
        entries.reserveCapacity(50_000)
        for i in 0..<50_000 {
            let name = i == 37_421 ? "产品2026_活动方案规划表.xlsx" : "module_file_\(i).swift"
            entries.append(IndexedEntry(
                path: "/Users/test/Work/folder_\(i % 200)/\(name)",
                name: name,
                parentPath: "/Users/test/Work/folder_\(i % 200)",
                extLower: i == 37_421 ? "xlsx" : "swift",
                isDirectory: false,
                isApplication: false,
                size: 4096,
                modifiedAt: 1_700_000_000
            ))
        }

        let engine = SearchEngine()
        let start = CFAbsoluteTimeGetCurrent()
        let results = engine.search(entries: entries, query: "hdgh .xlsx")
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        XCTAssertEqual(results.first?.entry.name, "产品2026_活动方案规划表.xlsx")
        // Should finish well under 300ms even in unoptimized debug tests
        XCTAssertLessThan(elapsedMs, 500.0)
    }

    // MARK: - Binary Cache Tests

    func testBinaryCacheRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory
        let url = tmpDir.appendingPathComponent("quickfind-test-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }

        let sample = [
            IndexedEntry(
                path: "/Applications/Notes.app",
                name: "Notes.app",
                parentPath: "/Applications",
                extLower: "app",
                isDirectory: true,
                isApplication: true,
                size: 0,
                modifiedAt: 1_710_000_000,
                localizedName: "备忘录"
            ),
            IndexedEntry(
                path: "/Users/test/文档/周报.md",
                name: "周报.md",
                parentPath: "/Users/test/文档",
                extLower: "md",
                isDirectory: false,
                isApplication: false,
                size: 2048,
                modifiedAt: 1_710_000_123
            )
        ]

        let now = Date(timeIntervalSince1970: 1_720_000_000)
        try IndexBinaryCache.save(entries: sample, indexedAt: now, to: url)

        let loaded = IndexBinaryCache.load(from: url)
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.entries.count, 2)
        XCTAssertEqual(loaded?.entries[0].localizedName, "备忘录")
        XCTAssertEqual(loaded?.entries[1].pinyinInitials, "zbm")
        XCTAssertEqual(loaded?.entries[1].pinyinFull, "zhoubao.md")
        XCTAssertEqual(loaded?.indexedAt.timeIntervalSince1970 ?? 0, now.timeIntervalSince1970, accuracy: 0.001)
    }

    // MARK: - DoubleTapDetector Tests

    func testDoubleTapCommandTriggersCleanly() {
        let detector = DoubleTapDetector(target: .command, maxTapDuration: 0.30, maxInterTapGap: 0.36)

        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: true, otherModifiersPressed: false, timestamp: 1.00))
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: false, otherModifiersPressed: false, timestamp: 1.08))
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: true, otherModifiersPressed: false, timestamp: 1.22))
        XCTAssertTrue(detector.handleFlagsChanged(targetPressed: false, otherModifiersPressed: false, timestamp: 1.30))

        // Immediately after trigger, detector resets to idle
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: true, otherModifiersPressed: false, timestamp: 1.38))
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: false, otherModifiersPressed: false, timestamp: 1.44))
    }

    func testDoubleTapCanceledByKeyPressLikeCmdC() {
        let detector = DoubleTapDetector(target: .command)

        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: true, otherModifiersPressed: false, timestamp: 2.00))
        detector.cancelDueToOtherInput() // user pressed 'C' for Cmd+C
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: false, otherModifiersPressed: false, timestamp: 2.09))
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: true, otherModifiersPressed: false, timestamp: 2.20))
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: false, otherModifiersPressed: false, timestamp: 2.26))
    }

    func testDoubleTapCanceledByLongHoldOrSlowGap() {
        let detector = DoubleTapDetector(target: .command, maxTapDuration: 0.30, maxInterTapGap: 0.35)

        // Too long first hold (0.6s)
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: true, otherModifiersPressed: false, timestamp: 10.00))
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: false, otherModifiersPressed: false, timestamp: 10.60))
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: true, otherModifiersPressed: false, timestamp: 10.75))
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: false, otherModifiersPressed: false, timestamp: 10.82))

        // Slow gap: second tap becomes new first tap, third quick tap completes it
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: true, otherModifiersPressed: false, timestamp: 20.00))
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: false, otherModifiersPressed: false, timestamp: 20.08))
        // Gap 0.60s > 0.35s -> resets to fresh firstDown
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: true, otherModifiersPressed: false, timestamp: 20.68))
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: false, otherModifiersPressed: false, timestamp: 20.75))
        // Quick follow-up completes double tap
        XCTAssertFalse(detector.handleFlagsChanged(targetPressed: true, otherModifiersPressed: false, timestamp: 20.90))
        XCTAssertTrue(detector.handleFlagsChanged(targetPressed: false, otherModifiersPressed: false, timestamp: 20.96))
    }
}

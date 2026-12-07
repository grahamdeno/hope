import XCTest
@testable import HopeCore

final class CaptionListTests: XCTestCase {
    func testTemplateImportsNothing() {
        XCTAssertEqual(CaptionList.parse(CaptionList.template).captions, [])
    }

    func testOneCaptionPerLineWithMarkersAndQuotesRemoved() {
        let text = """
        \u{FEFF}# comment
        ```
        - CAPTION_A
        * CAPTION_B
        12. CAPTION_C
        3) "CAPTION_D"

        3 words here
        10.5 stays
        ```
        """
        let parsed = CaptionList.parse(text)
        XCTAssertEqual(parsed.captions, ["CAPTION_A", "CAPTION_B", "CAPTION_C", "CAPTION_D", "3 words here", "10.5 stays"])
        XCTAssertEqual(parsed.repeats, 0)
        XCTAssertEqual(parsed.shortened, 0)
    }

    func testRepeatsAndLongLines() {
        let long = String(repeating: "x", count: CaptionOverlay.maxLength + 10)
        let parsed = CaptionList.parse("CAPTION_A\ncaption_a\n\(long)")
        XCTAssertEqual(parsed.captions.count, 2)
        XCTAssertEqual(parsed.repeats, 1)
        XCTAssertEqual(parsed.shortened, 1)
        XCTAssertEqual(parsed.captions[1].count, CaptionOverlay.maxLength)
    }

    func testMergeAddsOnlyNewAndReplaceStartsOver() {
        let now = Date(timeIntervalSince1970: 0)
        var used = CaptionListEntry(text: "CAPTION_A", addedAt: now)
        used.usedAt = now
        let merged = CaptionList.merge([used], adding: ["caption_a", "CAPTION_B"], replace: false, now: now)
        XCTAssertEqual(merged.added, 1)
        XCTAssertEqual(merged.alreadyThere, 1)
        XCTAssertEqual(merged.entries.map(\.text), ["CAPTION_A", "CAPTION_B"])
        XCTAssertTrue(merged.entries[0].isUsed)

        let replaced = CaptionList.merge([used], adding: ["CAPTION_A"], replace: true, now: now)
        XCTAssertEqual(replaced.added, 1)
        XCTAssertFalse(replaced.entries[0].isUsed)
    }

    func testMarkUsedMatchesExactWordsOnce() {
        let now = Date(timeIntervalSince1970: 0)
        var entries = CaptionList.merge([], adding: ["CAPTION_A", "CAPTION_B"], replace: false, now: now).entries
        XCTAssertFalse(CaptionList.markUsed(&entries, words: "CAPTION", now: now))
        XCTAssertTrue(CaptionList.markUsed(&entries, words: "  caption_b ", now: now))
        XCTAssertTrue(entries[1].isUsed)
        XCTAssertFalse(CaptionList.markUsed(&entries, words: "CAPTION_B", now: now))
        XCTAssertFalse(entries[0].isUsed)
    }
}

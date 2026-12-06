import XCTest
@testable import HopeCore

final class MoodEmojiTests: XCTestCase {
    func testLoneEmojiOnly() {
        XCTAssertEqual(MoodEmoji.loneEmoji(" 🔥 "), "🔥")
        XCTAssertNil(MoodEmoji.loneEmoji("🔥 tonight"))
        XCTAssertNil(MoodEmoji.loneEmoji("🔥🔥"))
        XCTAssertNil(MoodEmoji.loneEmoji("a"))
        XCTAssertNil(MoodEmoji.loneEmoji("7"))
        XCTAssertNil(MoodEmoji.loneEmoji(""))
    }

    func testMatchesFromHisSet() {
        let line = MoodEmoji.noteLine(for: "😩", in: MoodEmoji.starters)
        XCTAssertTrue(line?.contains("comfort me") == true)
        XCTAssertNil(MoodEmoji.noteLine(for: "🍕", in: MoodEmoji.starters))
        XCTAssertNil(MoodEmoji.noteLine(for: "😩 work was long", in: MoodEmoji.starters))
    }

    func testVariationSelectorsMatch() {
        let entries = [MoodEmoji.Entry(emoji: "❤️", meaning: "FACT_A")]
        XCTAssertNotNil(MoodEmoji.noteLine(for: "❤", in: entries))
        XCTAssertNotNil(MoodEmoji.noteLine(for: "❤️", in: entries))
    }

    func testEmptyMeaningIsIgnored() {
        XCTAssertNil(MoodEmoji.noteLine(for: "🔥", in: [MoodEmoji.Entry(emoji: "🔥", meaning: "  ")]))
    }

    func testStartersCoverEight() {
        XCTAssertEqual(MoodEmoji.starters.count, 8)
        XCTAssertEqual(Set(MoodEmoji.starters.map(\.emoji)).count, 8)
    }
}

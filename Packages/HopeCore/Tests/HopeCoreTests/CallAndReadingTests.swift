import XCTest
@testable import HopeCore

final class CallAndReadingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func ready(age: TimeInterval = 60, count: Int = 10, voice: String = "af_heart", text: String = "WORD_A") -> CallScript.Ready {
        CallScript.Ready(text: text, createdAt: now.addingTimeInterval(-age), chatCount: count, voiceID: voice)
    }

    func testFreshWhenRecentSameVoiceFewNewMessages() {
        XCTAssertTrue(CallScript.isFresh(ready(), now: now, chatCount: 12, voiceID: "af_heart"))
    }

    func testStaleWhenOldMovedOnOrOtherVoice() {
        XCTAssertFalse(CallScript.isFresh(nil, now: now, chatCount: 10, voiceID: "af_heart"))
        XCTAssertFalse(CallScript.isFresh(ready(age: CallScript.maxAge + 1), now: now, chatCount: 10, voiceID: "af_heart"))
        XCTAssertFalse(CallScript.isFresh(ready(), now: now, chatCount: 10 + CallScript.maxNewMessages, voiceID: "af_heart"))
        XCTAssertFalse(CallScript.isFresh(ready(), now: now, chatCount: 10, voiceID: "af_bella"))
        XCTAssertFalse(CallScript.isFresh(ready(text: ""), now: now, chatCount: 10, voiceID: "af_heart"))
        XCTAssertFalse(CallScript.isFresh(ready(age: -60), now: now, chatCount: 10, voiceID: "af_heart"))
    }

    func testCleanKeepsSpokenWordsOnly() {
        XCTAssertEqual(CallScript.clean("\"WORD_A *TOKEN_A* WORD_B 😊\""), "WORD_A WORD_B")
        XCTAssertNil(CallScript.clean("*TOKEN_A*"))
        XCTAssertNil(CallScript.clean("  "))
    }

    func testClock() {
        XCTAssertEqual(CallScript.clock(0), "0:00")
        XCTAssertEqual(CallScript.clock(42.7), "0:42")
        XCTAssertEqual(CallScript.clock(125), "2:05")
        XCTAssertEqual(CallScript.clock(-3), "0:00")
    }

    func testDriftStaysGentle() {
        for t in stride(from: 0.0, through: 60, by: 0.5) {
            let d = CallScript.drift(at: t)
            XCTAssertGreaterThanOrEqual(d.scale, 1.04 - 1e-9)
            XCTAssertLessThanOrEqual(d.scale, 1.16 + 1e-9)
            XCTAssertLessThanOrEqual(abs(d.dx), 0.04 + 1e-9)
            XCTAssertLessThanOrEqual(abs(d.dy), 0.04 + 1e-9)
        }
    }

    func testInstructionAsksForSpokenWordsOnly() {
        XCTAssertTrue(CallScript.instruction.contains("no emoji"))
        XCTAssertTrue(CallScript.instruction.contains("under 70 words"))
    }

    // MARK: Reading

    func testUnitsStartAtBlockAndSkipBreaks() {
        let blocks: [StoryLayout.Block] = [.paragraph("WORD_A."), .sceneBreak, .paragraph("WORD_B."), .paragraph("*TOKEN_A*"), .paragraph("WORD_C.")]
        XCTAssertEqual(ReadAloudPlan.units(blocks).map(\.block), [0, 2, 4])
        XCTAssertEqual(ReadAloudPlan.units(blocks, from: 1).map(\.text), ["WORD_B.", "WORD_C."])
        XCTAssertEqual(ReadAloudPlan.units(blocks, from: 99), [])
        XCTAssertEqual(ReadAloudPlan.units([]), [])
    }

    func testSplitLongParagraphAtSentences() {
        let sentence = String(repeating: "word ", count: 30).trimmingCharacters(in: .whitespaces) + ". "
        let paragraph = String(repeating: sentence, count: 10)
        let pieces = ReadAloudPlan.split(paragraph, limit: 400)
        XCTAssertGreaterThan(pieces.count, 1)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 400 })
        XCTAssertTrue(pieces.allSatisfy { $0.hasSuffix(".") })
        XCTAssertEqual(pieces.joined(separator: " ").filter { $0 == "." }.count, 10)
    }

    func testSplitCutsAnOverlongSentenceAtSpaces() {
        let long = String(repeating: "word ", count: 300)
        let pieces = ReadAloudPlan.split(long, limit: 100)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 100 && !$0.isEmpty })
        XCTAssertEqual(pieces.joined(separator: " ").split(separator: " ").count, 300)
    }

    func testShortParagraphIsOnePiece() {
        XCTAssertEqual(ReadAloudPlan.split("  WORD_A.  "), ["WORD_A."])
        XCTAssertEqual(ReadAloudPlan.split(""), [])
    }

    func testBufferAndHeat() {
        XCTAssertTrue(ReadAloudPlan.shouldMakeMore(bufferedSeconds: 10))
        XCTAssertFalse(ReadAloudPlan.shouldMakeMore(bufferedSeconds: ReadAloudPlan.aheadSeconds))
        XCTAssertEqual(ReadAloudPlan.heatAction(.fair), .go)
        XCTAssertEqual(ReadAloudPlan.heatAction(.serious), .waitForCool)
        XCTAssertEqual(ReadAloudPlan.heatAction(.critical), .stop)
        XCTAssertEqual(ReadAloudPlan.estimatedSeconds(String(repeating: "a", count: 150)), 10, accuracy: 0.01)
        XCTAssertEqual(ReadAloudPlan.estimatedSeconds(String(repeating: "a", count: 150), speed: 2), 5, accuracy: 0.01)
    }
}

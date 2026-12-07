import XCTest
@testable import HopeCore

final class ReadingScriptTests: XCTestCase {
    func testLinesAreSentencesWithPauses() {
        let blocks: [StoryLayout.Block] = [.paragraph("WORD_A one. WORD_B two?"), .sceneBreak, .paragraph("WORD_C three.")]
        let lines = ReadingScript.lines(blocks)
        XCTAssertEqual(lines.map(\.text), ["WORD_A one.", "WORD_B two?", "WORD_C three."])
        XCTAssertEqual(lines[0].range, 0..<11)
        XCTAssertEqual(lines[1].range, 12..<23)
        XCTAssertEqual(lines[0].pauseAfter, ReadingScript.sentencePause, accuracy: 0.001)
        XCTAssertEqual(lines[1].pauseAfter, ReadingScript.sceneBreakPause, accuracy: 0.001)
        XCTAssertEqual(lines[2].block, 2)
        XCTAssertEqual(lines[2].pauseAfter, ReadingScript.paragraphPause, accuracy: 0.001)
    }

    func testCleanReadsCapitalsAsWordsAndDashesAsPauses() {
        XCTAssertEqual(ReadingScript.clean("WAIT—no..."), "Wait, no…")
        XCTAssertEqual(ReadingScript.clean("WORD_A & WORD_B."), "WORD_A and WORD_B.")
    }

    func testSayItLike() {
        let list = [ReadingScript.SayLike(word: "name_a", say: "Nay Ma")]
        XCTAssertEqual(ReadingScript.clean("I met NAME_A today.", sayLike: list), "I met Nay Ma today.")
        // Only whole words.
        XCTAssertEqual(ReadingScript.clean("NAME_AB here.", sayLike: list), "NAME_AB here.")
    }

    func testLongSentenceIsCut() {
        let long = String(repeating: "word, ", count: 150) + "end."
        let ranges = ReadingScript.lineRanges(Array(long))
        XCTAssertGreaterThan(ranges.count, 1)
        XCTAssertTrue(ranges.allSatisfy { $0.count <= ReadingScript.maxLineCharacters })
    }

    func testSeekByRealLengths() {
        let d = [2.0, 2, 2, 2]
        XCTAssertEqual(ReadingScript.seek(durations: d, from: 1, elapsed: 1, seconds: -2), 0)
        XCTAssertEqual(ReadingScript.seek(durations: d, from: 1, elapsed: 1, seconds: 2), 2)
        XCTAssertEqual(ReadingScript.seek(durations: d, from: 1, elapsed: 1, seconds: 0.5), 2)
        XCTAssertNil(ReadingScript.seek(durations: d, from: 1, elapsed: 1, seconds: 10))
        XCTAssertEqual(ReadingScript.seek(durations: d, from: 1, elapsed: 1, seconds: -10), 0)
    }

    func testSectionsCoverEveryLineInOrder() {
        let text = String(repeating: "a", count: 140) + "."
        let lines = (0..<100).map { ReadingScript.Line(text: text, block: $0 / 3, range: 0..<141, pauseAfter: 0.25) }
        let sections = ReadingScript.sections(lines, seconds: 60)
        XCTAssertEqual(sections.first?.lowerBound, 0)
        XCTAssertEqual(sections.last?.upperBound, lines.count)
        for (a, b) in zip(sections, sections.dropFirst()) { XCTAssertEqual(a.upperBound, b.lowerBound) }
        XCTAssertGreaterThan(sections.count, 5)
        XCTAssertEqual(ReadingScript.sectionOrder([0..<2, 2..<4, 4..<6], from: 3), [1, 2, 0])
    }

    func testLineIndexAndFingerprint() {
        let blocks: [StoryLayout.Block] = [.paragraph("WORD_A one. WORD_B two?"), .paragraph("WORD_C three.")]
        let lines = ReadingScript.lines(blocks)
        XCTAssertEqual(ReadingScript.lineIndex(lines, block: 0, offset: 14), 1)
        XCTAssertEqual(ReadingScript.lineIndex(lines, block: 1, offset: 0), 2)
        XCTAssertEqual(ReadingScript.firstLine(lines, atOrAfter: 1), 2)
        let a = ReadingScript.fingerprint(title: "T", body: "B", sayLike: [], voice: "v", speed: 1)
        XCTAssertEqual(a, ReadingScript.fingerprint(title: "T", body: "B", sayLike: [], voice: "v", speed: 1))
        XCTAssertNotEqual(a, ReadingScript.fingerprint(title: "T", body: "B2", sayLike: [], voice: "v", speed: 1))
        XCTAssertNotEqual(a, ReadingScript.fingerprint(title: "T", body: "B", sayLike: [], voice: "w", speed: 1))
    }
}

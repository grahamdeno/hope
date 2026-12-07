import XCTest
@testable import HopeCore

final class ReadAlongTests: XCTestCase {
    private let para = "WORD_A one two. WORD_B three four! WORD_C five six?"

    func testUnitsCarryTheirRangeAndStartAtAWord() {
        let blocks: [StoryLayout.Block] = [.paragraph(para), .paragraph("WORD_D.")]
        let all = ReadAloudPlan.units(blocks)
        XCTAssertEqual(all.first?.range, 0..<para.count)
        let fromWord = ReadAloudPlan.units(blocks, from: 0, offset: 16)
        XCTAssertEqual(fromWord.map(\.text), ["WORD_B three four! WORD_C five six?", "WORD_D."])
        XCTAssertEqual(fromWord.first?.range, 16..<para.count)
        XCTAssertEqual(fromWord.last?.range, 0..<7)
    }

    func testPieceRangesMatchSplit() {
        let sentence = String(repeating: "word ", count: 30).trimmingCharacters(in: .whitespaces) + ". "
        let paragraph = String(repeating: sentence, count: 10)
        let chars = Array(paragraph)
        let ranges = ReadAloudPlan.pieceRanges(chars, limit: 400)
        XCTAssertEqual(ranges.map { String(chars[$0]) }, ReadAloudPlan.split(paragraph, limit: 400))
        XCTAssertTrue(ranges.allSatisfy { $0.count <= 400 })
    }

    func testSentenceKeepsClosingQuote() {
        let chars = Array("\"WORD_A.\" WORD_B?! WORD_C")
        XCTAssertEqual(ReadAlong.sentenceRange(chars, at: 2), 0..<9)
        XCTAssertEqual(ReadAlong.sentenceRange(chars, at: 12), 10..<18)
        XCTAssertEqual(ReadAlong.sentenceRange(chars, at: 22), 19..<25)
    }

    func testWords() {
        let chars = Array(" ab  cd e")
        XCTAssertEqual(ReadAlong.wordRanges(chars), [1..<3, 5..<7, 8..<9])
        XCTAssertEqual(ReadAlong.wordStart(chars, at: 6), 5)
        XCTAssertEqual(ReadAlong.wordStart(chars, at: 3), 5)
    }

    func testSeekBackLandsOnSentenceStart() {
        let blocks: [StoryLayout.Block] = [.paragraph(para), .sceneBreak, .paragraph(para)]
        // 1 s at 15 characters a second, from inside WORD_C's sentence: back to WORD_B's start.
        let back = ReadAlong.seek(blocks, from: .init(block: 0, offset: 40), seconds: -1)
        XCTAssertEqual(back, .init(block: 0, offset: 16))
        // Far back stops at the first paragraph's start.
        XCTAssertEqual(ReadAlong.seek(blocks, from: .init(block: 2, offset: 5), seconds: -60), .init(block: 0, offset: 0))
        // Back across a scene break into the previous paragraph.
        XCTAssertEqual(ReadAlong.seek(blocks, from: .init(block: 2, offset: 2), seconds: -1)?.block, 0)
    }

    func testSeekForwardNeverLandsBehind() {
        let blocks: [StoryLayout.Block] = [.paragraph(para), .paragraph(para)]
        let ahead = ReadAlong.seek(blocks, from: .init(block: 0, offset: 0), seconds: 1)
        XCTAssertEqual(ahead, .init(block: 0, offset: 16))
        // Inside the first sentence a short skip lands on the next word, not the sentence start.
        let long = "WORD_A " + String(repeating: "word ", count: 200) + "end."
        let near = ReadAlong.seek([.paragraph(long)], from: .init(block: 0, offset: 10), seconds: 1)
        XCTAssertNotNil(near)
        XCTAssertGreaterThan(near!.offset, 10)
        // Into the next paragraph, and nil past the end.
        XCTAssertEqual(ReadAlong.seek(blocks, from: .init(block: 0, offset: 40), seconds: 2)?.block, 1)
        XCTAssertNil(ReadAlong.seek(blocks, from: .init(block: 1, offset: 10), seconds: 30))
    }
}

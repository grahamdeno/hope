import XCTest
@testable import HopeCore

final class StoryContextTests: XCTestCase {
    private func paragraph(_ word: String, _ count: Int) -> String {
        Array(repeating: word, count: count).joined(separator: " ")
    }

    func testShortStoryGoesInWhole() {
        let text = [paragraph("FACT_A", 60), paragraph("FACT_B", 200)].joined(separator: "\n\n")
        XCTAssertEqual(EroticLiterature.storyContext(text), text)
    }

    func testLongStoryKeepsOpeningPicksAndRecent() {
        var paragraphs = [paragraph("OPEN", 50)]
        for _ in 0..<10 { paragraphs.append(paragraph("MIDDLE", 100)) }
        paragraphs.append(EroticLiterature.choiceMarkLine("NAME_A"))
        for _ in 0..<5 { paragraphs.append(paragraph("MIDDLE", 100)) }
        paragraphs.append(paragraph("LAST", 120))
        let context = EroticLiterature.storyContext(paragraphs.joined(separator: "\n\n"))
        XCTAssertTrue(context.hasPrefix(paragraphs[0]))
        XCTAssertTrue(context.contains("\n\n" + EroticLiterature.gapLine + "\n\n"))
        XCTAssertTrue(context.contains("(You chose: NAME_A.)"))
        XCTAssertTrue(context.hasSuffix(paragraphs.last!))
        // Opening + recent budget, plus the gap line and his pick.
        XCTAssertLessThanOrEqual(EroticLiterature.wordCount(context),
                                 EroticLiterature.openingWords + EroticLiterature.recentWords + 10)
        XCTAssertLessThan(EroticLiterature.wordCount(context), EroticLiterature.excerptWords)
    }

    func testLongOpeningIsClipped() {
        let text = [paragraph("OPEN", 300), paragraph("MIDDLE", 300), paragraph("LAST", 200)].joined(separator: "\n\n")
        let context = EroticLiterature.storyContext(text)
        XCTAssertEqual(context.components(separatedBy: "\n\n").first.map(EroticLiterature.wordCount),
                       EroticLiterature.openingWords)
        XCTAssertTrue(context.hasSuffix(paragraph("LAST", 200)))
    }

    func testOneHugeParagraphFallsBackToTail() {
        let text = paragraph("OPEN", 20) + "\n\n" + paragraph("LAST", 900)
        let context = EroticLiterature.storyContext(text)
        XCTAssertTrue(context.hasPrefix("OPEN"))
        XCTAssertTrue(context.hasSuffix("LAST"))
        XCTAssertLessThanOrEqual(EroticLiterature.wordCount(context), 20 + EroticLiterature.recentWords + 2)
    }

    func testInstructionLabelsTheGap() {
        let gapped = "OPEN\n\n\(EroticLiterature.gapLine)\n\nLAST"
        let messages = EroticLiterature.messages(request: "FACT_A", part: 3, words: 400, soFar: gapped, closing: false,
                                                 plan: [400, 400, 400, 400], offerChoices: true)
        let body = messages[1].content
        XCTAssertTrue(body.contains("Prose already written, its opening and then where it stopped"))
        // Extra lines (the choice instruction) still go in before the prose.
        let marker = body.range(of: EroticLiterature.choiceMarker)!, prose = body.range(of: "Prose already written")!
        XCTAssertLessThan(marker.lowerBound, prose.lowerBound)
        let plain = EroticLiterature.messages(request: "FACT_A", part: 2, words: 400, soFar: "LAST", closing: false)
        XCTAssertTrue(plain[1].content.contains("Prose already written (continue after it; do not copy it):\nLAST"))
    }
}

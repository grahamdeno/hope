import XCTest
@testable import HopeCore

final class FindTests: XCTestCase {
    func testTermsFoldCaseAccentsAndPunctuation() {
        XCTAssertEqual(Find.terms("Café, NAME_A!"), ["cafe", "name", "a"])
        XCTAssertEqual(Find.terms("   "), [])
    }

    func testEveryWordMustAppear() {
        let terms = Find.terms("FACT_A beach")
        XCTAssertGreaterThan(Find.score("We talked about FACT_A at the beach", terms: terms), 0)
        XCTAssertEqual(Find.score("We talked about FACT_A", terms: terms), 0)
    }

    func testPhraseRanksAboveScatteredWords() {
        let terms = Find.terms("blue door")
        let phrase = Find.score("the blue door was open", terms: terms)
        let scattered = Find.score("the door was blue", terms: terms)
        XCTAssertGreaterThan(phrase, scattered)
    }

    func testSnippetCentresOnTheMatch() {
        let text = String(repeating: "word ", count: 60) + "FACT_B here " + String(repeating: "more ", count: 60)
        let piece = Find.snippet(text, terms: Find.terms("FACT_B"), radius: 20)
        XCTAssertTrue(piece.contains("FACT_B"))
        XCTAssertTrue(piece.hasPrefix("…"))
        XCTAssertTrue(piece.hasSuffix("…"))
    }

    func testShortTextIsNotCut() {
        XCTAssertEqual(Find.snippet("short text", terms: ["short"]), "short text")
    }

    func testMeaningScoresStayBelowWordMatches() {
        XCTAssertLessThan(Find.meaningScore(cosine: 0.99), Find.score("x", terms: ["x"]))
    }
}

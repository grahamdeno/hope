import XCTest
@testable import HopeCore

/// Choice points and reading pace. Placeholder text only.
final class StoryChoiceTests: XCTestCase {
    func testChoicePartsNeverTheLast() {
        XCTAssertEqual(EroticLiterature.choiceParts(partCount: 1), [])
        XCTAssertEqual(EroticLiterature.choiceParts(partCount: 2), [1])
        XCTAssertEqual(EroticLiterature.choiceParts(partCount: 3), [1])
        XCTAssertEqual(EroticLiterature.choiceParts(partCount: 4), [2])
        XCTAssertEqual(EroticLiterature.choiceParts(partCount: 6), [2, 4])
        XCTAssertEqual(EroticLiterature.choiceParts(partCount: 11), [2, 5, 8])
        for count in 1...12 {
            XCTAssertTrue(EroticLiterature.choiceParts(partCount: count).allSatisfy { $0 >= 1 && $0 < count }, "\(count)")
        }
    }

    func testOptionsAreSplitFromTheProse() {
        let raw = "PROSE_A\n\nPROSE_B\nCHOICE: OPTION_A\n- choice: \"OPTION_B\"\n2. CHOICE: OPTION_C 10\nCHOICE: OPTION_D\nTRAILING"
        let split = EroticLiterature.splitChoices(raw)
        XCTAssertEqual(split.prose, "PROSE_A\n\nPROSE_B")
        XCTAssertEqual(split.choices, ["OPTION_A", "OPTION_B", "OPTION_C 10"])
        XCTAssertEqual(EroticLiterature.splitChoices("PROSE_A").choices, [])
        XCTAssertEqual(EroticLiterature.splitChoices("1990 was PROSE_A").prose, "1990 was PROSE_A")
    }

    func testTheInstructionAsksForOptionsAndCarriesThePick() {
        let plan = EroticLiterature.plan(words: 2000)
        let offer = EroticLiterature.messages(request: "R", part: 2, words: 400, soFar: "PROSE_A", closing: false,
                                              plan: plan, offerChoices: true)[1].content
        XCTAssertTrue(offer.contains(EroticLiterature.choiceMarker))
        let marker = offer.range(of: EroticLiterature.choiceMarker)!, prose = offer.range(of: "Prose already written")!
        XCTAssertLessThan(marker.lowerBound, prose.lowerBound)
        let closing = EroticLiterature.messages(request: "R", part: 5, words: 400, soFar: "P", closing: true, offerChoices: true)[1].content
        XCTAssertFalse(closing.contains(EroticLiterature.choiceMarker))
        let next = EroticLiterature.messages(request: "R", part: 3, words: 400, soFar: "P", closing: false,
                                             picked: "OPTION_A", slower: true)[1].content
        XCTAssertTrue(next.contains("He chose: OPTION_A"))
        XCTAssertTrue(next.contains("slower"))
        XCTAssertFalse(next.contains(EroticLiterature.choiceMarker))
    }

    func testChoosingOnlyAcceptsAnOffer() {
        let run = StoryRun(request: "R", plan: [400, 400], guided: false, nextPart: 2, choiceParts: [1], pending: ["A", "B"])
        XCTAssertTrue(run.isWaiting)
        XCTAssertNil(run.choosing("C"))
        let next = run.choosing("B", slower: true)
        XCTAssertEqual(next?.picked, "B")
        XCTAssertEqual(next?.pending, [])
        XCTAssertEqual(next?.slower, true)
        XCTAssertFalse(next!.isWaiting)
    }

    func testSpokenOptionsAndMark() {
        XCTAssertEqual(EroticLiterature.spokenChoices(["A", "B"]), "What happens next? 1: A. 2: B. Tap your choice.")
        XCTAssertEqual(EroticLiterature.spokenChoices([]), "")
        XCTAssertEqual(EroticLiterature.choiceMarkLine("A"), "(You chose: A.)")
    }

    func testPace() {
        XCTAssertEqual(ReadingPace.normal.speed(1), 1)
        XCTAssertEqual(ReadingPace.slower.speed(1), 0.85, accuracy: 0.001)
        XCTAssertEqual(ReadingPace.slower.speed(0.5), 0.5)
        XCTAssertEqual(ReadingPace.normal.paragraphPause, 0)
        XCTAssertGreaterThan(ReadingPace.slower.paragraphPause, 0)
        XCTAssertEqual(ReadingPace.normal.playbackRate, 1)
        XCTAssertEqual(ReadingPace.slower.playbackRate, 0.85, accuracy: 0.001)
    }

    func testOlderSavedCategoriesStillOpen() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"NAME_A"}"#
        let c = try JSONDecoder().decode(StoryCategory.self, from: Data(json.utf8))
        XCTAssertEqual(c.name, "NAME_A")
        XCTAssertEqual(c.minutes, 0)
        XCTAssertFalse(c.choices)
        let back = try JSONDecoder().decode(StoryCategory.self, from: JSONEncoder().encode(StoryCategory(name: "N", choices: true)))
        XCTAssertTrue(back.choices)
    }
}

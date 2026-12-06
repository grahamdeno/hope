import XCTest
@testable import HopeCore

/// "She walks me through it": a second-person, scripted narrative. Placeholder text only.
final class GuidedStoryTests: XCTestCase {
    func testSteeringTagsAGuidedRequest() {
        let ask = EroticLiterature.steered(" REQUEST_A ", tone: .tender, heat: .any, voice: .guided)
        XCTAssertEqual(ask, "[Guided] Tone: tender. REQUEST_A")
        XCTAssertTrue(EroticLiterature.isGuided(ask))
        XCTAssertEqual(EroticLiterature.withoutGuidedTag(ask), "Tone: tender. REQUEST_A")
        XCTAssertFalse(EroticLiterature.isGuided(EroticLiterature.steered("REQUEST_A", tone: .any, heat: .any, voice: .first)))
        XCTAssertEqual(EroticLiterature.withoutGuidedTag("REQUEST_A"), "REQUEST_A")
    }

    func testTheGuidedReadIsAboutEightMinutes() {
        XCTAssertEqual(EroticLiterature.guidedTargetWords, 1750)
        XCTAssertGreaterThanOrEqual(EroticLiterature.guidedTargetWords, EroticLiterature.guidedMinWords)
        XCTAssertLessThanOrEqual(EroticLiterature.guidedTargetWords, EroticLiterature.guidedMaxWords)
        XCTAssertEqual(EroticLiterature.readingMinutes(1750), 8)
        XCTAssertEqual(EroticLiterature.partTargets(guided: true).count, 4)
        XCTAssertEqual(EroticLiterature.partTargets(guided: false), EroticLiterature.partWordTargets)
        XCTAssertTrue(EroticLiterature.shouldWritePart(4, wordsSoFar: 1300, guided: true))
        XCTAssertTrue(EroticLiterature.shouldWritePart(5, wordsSoFar: 1300, guided: true))
        XCTAssertFalse(EroticLiterature.shouldWritePart(5, wordsSoFar: 1500, guided: true))
        XCTAssertFalse(EroticLiterature.shouldWritePart(6, wordsSoFar: 0, guided: true))
        XCTAssertEqual(EroticLiterature.wordTarget(part: 1, guided: true), 450)
        XCTAssertEqual(EroticLiterature.wordTarget(part: 5, guided: true), 300)
        XCTAssertEqual(EroticLiterature.wordTarget(part: 1, guided: false), 400)
    }

    func testTheGuidedPromptKeepsTheHardRules() {
        let messages = EroticLiterature.messages(request: "[Guided] REQUEST_A", part: 1, words: 450, soFar: "",
                                                 closing: false, guided: true)
        let system = messages[0].content
        for rule in PromptBuilder.fixedRules {
            XCTAssertTrue(system.contains(rule), rule)
        }
        XCTAssertTrue(system.contains("fictional adult woman over 18"))
        XCTAssertTrue(system.contains("Never portray a real person"))
        XCTAssertTrue(system.contains("Never mention children or his family"))
        let user = messages[1].content
        XCTAssertTrue(user.contains("REQUEST_A"))
        XCTAssertFalse(user.contains("[Guided]"))
        XCTAssertTrue(user.contains("second person"))
        XCTAssertTrue(user.contains("No numbered steps"))
        XCTAssertTrue(user.contains("TITLE:"))
        XCTAssertTrue(user.contains("never mention children or his family"))
        let close = EroticLiterature.messages(request: "REQUEST_A", part: 4, words: 400, soFar: "PROSE_A",
                                              closing: true, guided: true)[1].content
        XCTAssertTrue(close.contains("bring it to an end"))
        XCTAssertTrue(close.contains("PROSE_A"))
        XCTAssertFalse(close.contains("TITLE:"))
        // The usual story prompt is unchanged.
        XCTAssertEqual(EroticLiterature.messages(request: "REQUEST_A", part: 1, words: 400, soFar: "", closing: false)[0].content,
                       EroticLiterature.systemPrompt())
    }

    func testAGuidedReadingPausesOnlyBetweenParagraphs() {
        let units = [ReadAloudPlan.Unit(text: "A", block: 0), ReadAloudPlan.Unit(text: "B", block: 0),
                     ReadAloudPlan.Unit(text: "C", block: 2)]
        XCTAssertEqual(ReadAloudPlan.pauseAfter(0, in: units, guided: true), 0)
        XCTAssertEqual(ReadAloudPlan.pauseAfter(1, in: units, guided: true), ReadAloudPlan.guidedPauseSeconds)
        XCTAssertEqual(ReadAloudPlan.pauseAfter(2, in: units, guided: true), 0)
        XCTAssertEqual(ReadAloudPlan.pauseAfter(1, in: units, guided: false), 0)
    }
}

import XCTest
@testable import HopeCore

/// The storyline step: a short idea becomes one beat per page before the outline and the director
/// rows. Placeholder tokens only.
final class StorylineTests: XCTestCase {
    func testTwentyPagesAreAskedInTwoRepliesThatEachFit() {
        XCTAssertEqual(Comics.storylineRanges(pageCount: 20), [0..<10, 10..<20])
        XCTAssertEqual(Comics.storylineRanges(pageCount: 8), [0..<8])
        XCTAssertEqual(Comics.storylineRanges(pageCount: 99).last, 10..<20)
        XCTAssertEqual(Comics.storylineRanges(pageCount: 0), [0..<1])
        for range in Comics.storylineRanges(pageCount: 20) {
            XCTAssertLessThanOrEqual(Comics.storylineTokens(beats: range.count), 800)
            XCTAssertGreaterThanOrEqual(Comics.storylineTokens(beats: range.count), range.count * 45)
        }
        XCTAssertGreaterThanOrEqual(Comics.outlineTokens(pageCount: 20, withStoryline: true), 20 * 20 + 120)
    }

    func testInstructionCarriesThePacingRulesAndTheAdultRules() {
        let text = Comics.storylineInstruction(prompt: "IDEA_A", pageCount: 20, herName: "NAME_A", range: 0..<10)
        for part in ["IDEA_A", "pages 1 to 10 of 20", "starts in the middle", "No meeting, arrival, small talk",
                     "escalation, not delay", "changes at least one thing", "never on a page of its own",
                     "LINE:", "BEAT n:", "exactly 10 BEAT lines", "Never include anyone under 18", "his children"] {
            XCTAssertTrue(text.contains(part), part)
        }
        XCTAssertTrue(text.contains("Keep rising"))
        XCTAssertFalse(text.contains("no wind-down"))
        let last = Comics.storylineInstruction(prompt: "IDEA_A", pageCount: 20, herName: "", range: 10..<20,
                                               soFar: Comics.Storyline(line: "LINE_A", beats: ["BEAT_A", "BEAT_B"]))
        XCTAssertTrue(last.contains("most intense beat of all"))
        XCTAssertTrue(last.contains("Through-line: LINE_A"))
        XCTAssertTrue(last.contains("1: BEAT_A"))
        XCTAssertFalse(last.contains("LINE: one sentence"))
    }

    func testParsingPlacesBeatsByNumberAndKeepsGapsEmpty() {
        let reply = """
        LINE: LINE_A
        BEAT 1: BEAT_A
        **BEAT 3**: BEAT_C: with a colon
        - BEAT 4: BEAT_D
        chatter that isn't a beat
        """
        let plan = Comics.parseStoryline(reply, range: 0..<5)
        XCTAssertEqual(plan.line, "LINE_A")
        XCTAssertEqual(plan.beats, ["BEAT_A", "", "BEAT_C: with a colon", "BEAT_D", ""])
        let second = Comics.parseStoryline("BEAT 11: BEAT_K\nBEAT 12: BEAT_L", range: 10..<20)
        XCTAssertEqual(second.beats.prefix(3), ["BEAT_K", "BEAT_L", ""])
        // Unnumbered beats fill in order.
        XCTAssertEqual(Comics.parseStoryline("BEAT: BEAT_A\nBEAT: BEAT_B", range: 0..<3).beats, ["BEAT_A", "BEAT_B", ""])
        XCTAssertTrue(Comics.parseStoryline("nothing useful", range: 0..<3).isEmpty)
    }

    func testStorylineSurvivesBeingSavedAndJoined() {
        let a = Comics.Storyline(line: "LINE_A", beats: (1...10).map { "BEAT_\($0)" })
        let b = Comics.Storyline(line: "", beats: (11...20).map { "BEAT_\($0)" })
        let joined = Comics.joinStoryline([a, b])
        XCTAssertEqual(joined.beats.count, 20)
        XCTAssertEqual(joined.line, "LINE_A")
        let saved = Comics.parseSavedStoryline(joined.text, pageCount: 20)
        XCTAssertEqual(saved, joined)
        XCTAssertEqual(saved.beat(at: 19), "BEAT_20")
        XCTAssertEqual(saved.beat(at: 20), "")
    }

    func testOutlineFollowsTheStorylineAndStaysSmall() {
        let plan = Comics.Storyline(line: "LINE_A", beats: ["BEAT_A", "BEAT_B"])
        let text = Comics.outlineInstruction(prompt: "IDEA_A", pageCount: 2, herName: "", storyline: plan)
        XCTAssertTrue(text.contains("1: BEAT_A"))
        XCTAssertTrue(text.contains("Through-line: LINE_A"))
        XCTAssertTrue(text.contains("woman or man"))
        XCTAssertFalse(text.contains("SUMMARY"))
        XCTAssertTrue(text.contains("Never include anyone under 18"))
        // Without a storyline the outline is the one it was.
        XCTAssertTrue(Comics.outlineInstruction(prompt: "IDEA_A", pageCount: 2, herName: "").contains("SUMMARY"))
        // Page lines without a summary still parse.
        let outline = Comics.parseOutline("TITLE: TITLE_A\nPAGE 1 | PANELS: 3\nPAGE 2 | PANELS: 5", pageCount: 2)
        XCTAssertEqual(outline.pages.map(\.panels), [3, 5])
        XCTAssertEqual(outline.pages.map(\.summary), ["", ""])
    }

    func testEachPageScriptKnowsItsBeatAndTheWholePlan() {
        let beats = (1...20).map { "BEAT_\($0) one two three four five six seven eight nine ten eleven twelve" }
        let plan = Comics.Storyline(line: "LINE_A", beats: beats)
        let text = Comics.scriptInstruction(premise: "PREMISE_A", herName: "NAME_A", others: [], page: 7, pageCount: 20,
                                            panelCount: 3, story: "", storyline: plan)
        XCTAssertTrue(text.contains("This page's beat: BEAT_7 one two three four five six seven eight nine ten eleven twelve"))
        XCTAssertTrue(text.contains("Through-line: LINE_A"))
        // The neighbours are in full, far pages are clipped but still listed.
        XCTAssertTrue(text.contains("6: BEAT_6 one two three four five six seven eight nine ten eleven twelve"))
        XCTAssertTrue(text.contains("8: BEAT_8 one two three four five six seven eight nine ten eleven twelve"))
        XCTAssertTrue(text.contains("20: BEAT_20 one two three four five six seven eight…"))
        XCTAssertTrue(text.contains("1: BEAT_1 one two three four five six seven eight…"))
        XCTAssertTrue(text.contains("no scene-setting"))
        XCTAssertTrue(text.contains("Never include anyone under 18"))
        for field in ["PEOPLE:", "PLACEMENT:", "CHANGE:", "TONE:", "NOT:"] { XCTAssertTrue(text.contains(field), field) }
        // A page with no beat (or no storyline) is asked for as before.
        let none = Comics.scriptInstruction(premise: "PREMISE_A", herName: "", others: [], page: 1, pageCount: 2, panelCount: 2, story: "")
        XCTAssertFalse(none.contains("STORYLINE"))
        let gap = Comics.scriptInstruction(premise: "PREMISE_A", herName: "", others: [], page: 2, pageCount: 2, panelCount: 2, story: "",
                                           storyline: Comics.Storyline(line: "", beats: ["BEAT_A", ""]))
        XCTAssertFalse(gap.contains("STORYLINE"))
    }

    func testAMinorInTheStorylineIsCaught() {
        let plan = Comics.parseStoryline("LINE: LINE_A\nBEAT 1: BEAT_A with a teen", range: 0..<2)
        XCTAssertTrue(Comics.mentionsMinor([plan.line] + plan.beats))
        let clean = Comics.parseStoryline("LINE: LINE_A\nBEAT 1: BEAT_A", range: 0..<2)
        XCTAssertFalse(Comics.mentionsMinor([clean.line] + clean.beats))
    }
}

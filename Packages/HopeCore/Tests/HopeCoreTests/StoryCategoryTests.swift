import XCTest
@testable import HopeCore

/// Story categories, recipes and read lengths. Placeholder text only.
final class StoryCategoryTests: XCTestCase {
    private func category() -> StoryCategory {
        StoryCategory(name: "NAME_A", role: "ROLE_A", seeds: ["SEED_A", "SEED_B"], arc: ["ARC_A", "ARC_B"],
                      beats: ["BEAT_A", "BEAT_B", "BEAT_C"], settings: ["SET_A", "SET_B"], ends: ["END_A", "END_B"])
    }

    func testLinesAreCleanedOnePerLine() {
        XCTAssertEqual(StoryCategory.lines(" A \n\n B\r\nC  "), ["A", "B", "C"])
    }

    func testTheDraftUsesHisListsAndAvoidsLastTime() {
        let c = category()
        let first = c.draft(pick: { _ in 0 })
        XCTAssertEqual(first.setting, "SET_A")
        XCTAssertEqual(first.end, "END_A")
        XCTAssertEqual(first.beats, ["BEAT_A", "BEAT_B", "BEAT_C"])
        let second = c.draft(avoiding: first, pick: { _ in 0 })
        XCTAssertEqual(second.setting, "SET_B")
        XCTAssertEqual(second.end, "END_B")
        XCTAssertEqual(StoryCategory().draft().setting, "")
    }

    func testTheRequestFollowsTheGuideShape() {
        var r = StoryRecipe(setting: "SET_A", end: "END_A", beats: ["BEAT_A", " ", "BEAT_B"], mustHave: "MUST_A")
        XCTAssertEqual(r.request, "Setting: SET_A. It builds to: END_A. Beats in order: BEAT_A; then BEAT_B. Must include: MUST_A.")
        r.tweaks = [.slower]
        XCTAssertTrue(r.request.hasSuffix(StoryTweak.slower.line))
        XCTAssertEqual(StoryRecipe().request, "")
        XCTAssertEqual(r.words, EroticLiterature.promptWords(r.request))
    }

    func testTweaks() {
        let c = category()
        let base = c.draft(pick: { _ in 0 })
        XCTAssertEqual(c.applying(.differentSetting, to: base, pick: { _ in 0 }).setting, "SET_B")
        let longer = c.applying(.longer, to: base)
        // The category is guided by default, so it starts at eight minutes.
        XCTAssertEqual(c.length, .eight)
        XCTAssertEqual(longer.minutes, EroticLiterature.ReadLength.twelve.rawValue)
        XCTAssertEqual(c.applying(.longer, to: longer).minutes, 15)
        let teased = c.applying(.teasing, to: c.applying(.teasing, to: base))
        XCTAssertEqual(teased.tweaks, [.teasing])
    }

    func testTheBriefIsCappedAndCarriesTheArcInOrder() {
        let c = category()
        XCTAssertTrue(c.brief.contains("ROLE_A"))
        XCTAssertTrue(c.brief.contains("1) ARC_A 2) ARC_B"))
        XCTAssertEqual(StoryCategory().brief, "")
        let big = StoryCategory(role: Array(repeating: "WORD", count: 500).joined(separator: " "))
        XCTAssertLessThanOrEqual(EroticLiterature.promptWords(big.brief), StoryCategory.briefWordCap)
    }

    func testTheBriefGoesAfterHisRequestAndBeforeTheRules() {
        let m = EroticLiterature.messages(request: "REQUEST_A", part: 1, words: 400, soFar: "", closing: false, brief: "BRIEF_A")
        let text = m[1].content
        let req = text.range(of: "REQUEST_A")!, brief = text.range(of: "BRIEF_A")!, rules = text.range(of: "Do not repeat these rules")!
        XCTAssertLessThan(req.lowerBound, brief.lowerBound)
        XCTAssertLessThan(brief.lowerBound, rules.lowerBound)
        for rule in PromptBuilder.fixedRules { XCTAssertTrue(m[0].content.contains(rule)) }
        XCTAssertEqual(EroticLiterature.withBrief("X\n\nY", brief: ""), "X\n\nY")
    }

    func testReadLengthsScaleTheParts() {
        XCTAssertEqual(EroticLiterature.ReadLength.allCases.map(\.rawValue), [3, 5, 8, 12, 15, 20])
        for length in EroticLiterature.ReadLength.allCases {
            let plan = EroticLiterature.plan(words: length.words)
            XCTAssertEqual(plan.reduce(0, +), length.words, length.label)
            XCTAssertGreaterThanOrEqual(plan.count, 2)
            XCTAssertTrue(plan.allSatisfy { $0 <= EroticLiterature.wordsPerPart + 10 }, length.label)
            XCTAssertLessThanOrEqual(EroticLiterature.replyTokens(forWords: plan.max()!), 960)
        }
        XCTAssertEqual(EroticLiterature.plan(words: EroticLiterature.ReadLength.twenty.words).count, 11)
        XCTAssertEqual(EroticLiterature.ReadLength.nearest(7), .eight)
        XCTAssertEqual(EroticLiterature.ReadLength.nearest(99), .twenty)
        XCTAssertEqual(EroticLiterature.ReadLength.twenty.longer, .twenty)
        XCTAssertEqual(StoryCategory(voice: EroticLiterature.Voice.guided.rawValue).length, .eight)
        XCTAssertEqual(StoryCategory(voice: EroticLiterature.Voice.first.rawValue).length, .five)
        XCTAssertEqual(StoryCategory(minutes: 15).length, .fifteen)
    }

    func testExtraPartOnlyWhenShort() {
        let plan = EroticLiterature.plan(words: 2000)
        XCTAssertTrue(EroticLiterature.shouldWritePart(plan.count, wordsSoFar: 0, plan: plan))
        XCTAssertTrue(EroticLiterature.shouldWritePart(plan.count + 1, wordsSoFar: 1000, plan: plan))
        XCTAssertFalse(EroticLiterature.shouldWritePart(plan.count + 1, wordsSoFar: 1900, plan: plan))
        XCTAssertFalse(EroticLiterature.shouldWritePart(plan.count + 2, wordsSoFar: 0, plan: plan))
    }

    func testLongStoriesTellHerWhereSheIs() {
        let plan = EroticLiterature.plan(words: 4600)
        let first = EroticLiterature.instruction(request: "R", part: 1, words: plan[0], soFar: "", closing: false, plan: plan)
        XCTAssertTrue(first.contains("part 1 of 11"))
        XCTAssertTrue(first.contains("4600 words"))
        let guided = EroticLiterature.guidedInstruction(request: "R", part: 11, words: plan[10], soFar: "P", closing: true, plan: plan)
        XCTAssertTrue(guided.contains("last part"))
        XCTAssertTrue(guided.contains("20 minutes"))
    }

    func testLibraryRoundTrips() throws {
        let c = category()
        let lib = StoryCategoryLibrary(categories: [c], favorites: [StoryFavorite(name: "FAV_A", recipe: c.draft(pick: { _ in 0 }))],
                                       last: c.draft(pick: { _ in 1 }))
        let back = try JSONDecoder().decode(StoryCategoryLibrary.self, from: JSONEncoder().encode(lib))
        XCTAssertEqual(back, lib)
        XCTAssertEqual(back.category(c.id)?.name, "NAME_A")
        XCTAssertNil(back.category(nil))
    }
}

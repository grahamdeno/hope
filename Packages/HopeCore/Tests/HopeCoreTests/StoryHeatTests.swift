import XCTest
@testable import HopeCore

/// Story pacing by heat, and stories saved for tonight. Placeholder text only.
final class StoryHeatTests: XCTestCase {
    func testPacingEasesOffAsThePhoneWarms() {
        let order: [ModelUpdates.Heat] = [.nominal, .fair, .serious, .critical]
        let plans = order.map(StoryHeat.plan)
        for (a, b) in zip(plans, plans.dropFirst()) {
            XCTAssertLessThanOrEqual(a.tokenPause, b.tokenPause)
            XCTAssertGreaterThanOrEqual(a.chunkTokens, b.chunkTokens)
            XCTAssertLessThan(a.chunkRest, b.chunkRest)
        }
        XCTAssertTrue(plans[0].useDraft)
        XCTAssertFalse(plans[2].useDraft)
        XCTAssertFalse(plans[3].useDraft)
        XCTAssertGreaterThan(plans[0].chunkRest, 0)
    }

    func testRestComesEveryChunk() {
        let plan = StoryHeat.plan(.serious)
        XCTAssertFalse(StoryHeat.restDue(produced: plan.chunkTokens - 1, lastRestAt: 0, plan: plan))
        XCTAssertTrue(StoryHeat.restDue(produced: plan.chunkTokens, lastRestAt: 0, plan: plan))
        XCTAssertFalse(StoryHeat.restDue(produced: plan.chunkTokens + 5, lastRestAt: plan.chunkTokens, plan: plan))
    }

    func testTonightStoryRoundTrips() throws {
        let story = TonightStory(request: "REQUEST_A", brief: "BRIEF_A", minutes: 12, choices: true,
                                 recipe: StoryRecipe(setting: "SET_A"))
        let back = try JSONDecoder().decode([TonightStory].self, from: JSONEncoder().encode([story]))
        XCTAssertEqual(back, [story])
        XCTAssertEqual(back[0].tries, 0)
        XCTAssertEqual(TonightStory.maxTries, 2)
    }

    func testStoryJobsShowOnTheBoard() {
        XCTAssertEqual(JobBoard.Kind.story.label, "Story")
        XCTAssertFalse(JobBoard.Kind.story.symbol.isEmpty)
    }
}

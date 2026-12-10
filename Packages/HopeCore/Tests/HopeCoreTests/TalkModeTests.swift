import XCTest
@testable import HopeCore

final class TalkModeTests: XCTestCase {
    func testCuesMatchWholeWordsAndStems() {
        XCTAssertEqual(TalkMode.cueCount("A philosophical question about free will"), 2)
        XCTAssertEqual(TalkMode.cueCount("Nietzsche and the will to power"), 2)
        XCTAssertEqual(TalkMode.cueCount("good morning"), 0, "no stray substring matches")
        XCTAssertEqual(TalkMode.cueCount("I'm hungry, what's for dinner"), 0)
        XCTAssertEqual(TalkMode.cueCount("Kierkegaard"), 1)
    }

    func testIntimateMessageVotesPassionateAtOnce() {
        let vote = TalkMode.vote("anything at all", intimate: true, lean: 0.3)
        XCTAssertEqual(vote, TalkMode.Vote(mode: .passionate, strong: true))
    }

    func testClearThinkingMessageVotesThoughtful() {
        let text = "Do you believe free will is real, or is determinism the honest answer about human nature?"
        XCTAssertEqual(TalkMode.vote(text, intimate: false, lean: nil).mode, .thoughtful)
        XCTAssertEqual(TalkMode.vote(text, intimate: false, lean: -0.2).mode, .thoughtful, "strong cues win over the embedding")
    }

    func testShortRepliesDoNotVote() {
        XCTAssertEqual(TalkMode.vote("yes", intimate: false, lean: 0.2), .unsure)
        XCTAssertEqual(TalkMode.vote("go on", intimate: false, lean: -0.2), .unsure)
    }

    func testEmbeddingLeanDecidesWithoutCues() {
        let long = "WORD_A WORD_B WORD_C WORD_D WORD_E WORD_F WORD_G WORD_H WORD_I"
        XCTAssertEqual(TalkMode.vote(long, intimate: false, lean: 0.1).mode, .thoughtful)
        XCTAssertEqual(TalkMode.vote(long, intimate: false, lean: -0.1).mode, .passionate)
        XCTAssertEqual(TalkMode.vote(long, intimate: false, lean: 0.0), .unsure)
    }

    func testOneCueNeedsTheEmbeddingToAgree() {
        let text = "WORD_A WORD_B truth WORD_C WORD_D"
        XCTAssertEqual(TalkMode.vote(text, intimate: false, lean: 0.01).mode, .thoughtful)
        XCTAssertEqual(TalkMode.vote(text, intimate: false, lean: -0.01), .unsure)
    }

    func testTwoVotesInARowChangeTheRegister() {
        var state = TalkMode.State()
        XCTAssertFalse(state.apply(TalkMode.Vote(mode: .thoughtful)))
        XCTAssertEqual(state.mode, .passionate)
        XCTAssertTrue(state.apply(TalkMode.Vote(mode: .thoughtful)))
        XCTAssertEqual(state.mode, .thoughtful)
        XCTAssertEqual(state.repliesSinceChange, 0)
    }

    func testAVoteForTheCurrentRegisterClearsTheLean() {
        var state = TalkMode.State()
        state.apply(TalkMode.Vote(mode: .thoughtful))
        state.apply(TalkMode.Vote(mode: .passionate))
        XCTAssertFalse(state.apply(TalkMode.Vote(mode: .thoughtful)))
        XCTAssertEqual(state.mode, .passionate)
    }

    func testUnsureLeavesTheLean() {
        var state = TalkMode.State()
        state.apply(TalkMode.Vote(mode: .thoughtful))
        state.apply(.unsure)
        XCTAssertTrue(state.apply(TalkMode.Vote(mode: .thoughtful)))
    }

    func testStrongVoteChangesAtOnce() {
        var state = TalkMode.State(mode: .thoughtful)
        XCTAssertTrue(state.apply(TalkMode.Vote(mode: .passionate, strong: true)))
        XCTAssertEqual(state.mode, .passionate)
    }

    func testBlendAndHeldChoice() {
        XCTAssertEqual(TalkMode.blend(repliesSinceChange: 0), 0.5)
        XCTAssertEqual(TalkMode.blend(repliesSinceChange: 1), 0.8)
        XCTAssertEqual(TalkMode.blend(repliesSinceChange: 5), 1)
        let state = TalkMode.State(mode: .thoughtful)
        XCTAssertEqual(TalkMode.effective(choice: .passionate, state: state), .passionate)
        XCTAssertEqual(TalkMode.effective(choice: .auto, state: state), .thoughtful)
    }

    func testTemperatureIsCoolerWhenThoughtfulAndNeverWarmer() {
        XCTAssertEqual(TalkMode.temperature(base: 0.9, mode: .passionate, blend: 1), 0.9)
        XCTAssertEqual(TalkMode.temperature(base: 0.9, mode: .thoughtful, blend: 1), 0.7)
        XCTAssertEqual(TalkMode.temperature(base: 0.9, mode: .thoughtful, blend: 0.5), 0.8)
        XCTAssertEqual(TalkMode.temperature(base: 0.4, mode: .thoughtful, blend: 1), 0.4, "never above his setting")
        XCTAssertEqual(TalkMode.temperature(base: 0.6, mode: .thoughtful, blend: 1), 0.45)
    }

    func testReplyLengthAndNoteLine() {
        XCTAssertEqual(TalkMode.replyTokens(mode: .passionate, blend: 1), PromptFit.replyTokens)
        XCTAssertEqual(TalkMode.replyTokens(mode: .thoughtful, blend: 1), TalkMode.thoughtfulReplyTokens)
        XCTAssertNil(TalkMode.noteLine(mode: .passionate, blend: 1))
        XCTAssertNotNil(TalkMode.noteLine(mode: .passionate, blend: 0.5))
        XCTAssertNotNil(TalkMode.noteLine(mode: .thoughtful, blend: 1))
    }

    func testStateRoundTrips() throws {
        var state = TalkMode.State()
        state.apply(TalkMode.Vote(mode: .thoughtful))
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(TalkMode.State.self, from: data), state)
    }
}

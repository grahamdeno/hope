import XCTest
@testable import HopeCore

final class ThinkingCloudTests: XCTestCase {
    override func tearDown() {
        ChildrenGuard.familyNames = []
        ChildrenGuard.privateNames = []
        super.tearDown()
    }

    private var intimateWord: String { ChildrenGuard.sexualTerms[0] }

    func testIntimateAndFamilyLinesStayOnThePhone() {
        ChildrenGuard.familyNames = ["NAME_A"]
        XCTAssertTrue(ThinkingCloud.mayLeave("What do you make of free will?"))
        XCTAssertFalse(ThinkingCloud.mayLeave("FACT_A \(intimateWord) FACT_B"))
        XCTAssertFalse(ThinkingCloud.mayLeave("NAME_A asked me about that today"))
        XCTAssertFalse(ThinkingCloud.mayLeave("the kids were loud"))
    }

    func testTurnsDropWhatCantLeaveAndKeepOrder() throws {
        let all = [
            PromptMessage(role: .assistant, content: "WORD_A"),
            PromptMessage(role: .user, content: "FACT_A \(intimateWord)"),
            PromptMessage(role: .assistant, content: "WORD_B\n[photo: WORD_C]"),
            PromptMessage(role: .user, content: "First question"),
            PromptMessage(role: .user, content: "Second question"),
        ]
        let turns = try XCTUnwrap(ThinkingCloud.turns(all))
        XCTAssertEqual(turns.first?.role, .user, "starts with him")
        XCTAssertEqual(turns.last?.role, .user)
        XCTAssertEqual(turns.last?.content, "First question\n\nSecond question", "same-role neighbours joined")
        XCTAssertFalse(turns.contains { $0.content.contains(intimateWord) })
        XCTAssertFalse(turns.contains { $0.content.contains("[photo") })
    }

    func testNewestMessageThatCantLeaveMeansNoCloud() {
        let all = [PromptMessage(role: .user, content: "FACT_A \(intimateWord)")]
        XCTAssertNil(ThinkingCloud.turns(all))
        XCTAssertNil(ThinkingCloud.turns([PromptMessage(role: .assistant, content: "WORD_A")]))
    }

    func testHardSwitchSessionSendsEverythingButTheOneLine() throws {
        ChildrenGuard.familyNames = ["NAME_A"]
        let session = [
            PromptMessage(role: .assistant, content: "WORD_A"),
            PromptMessage(role: .user, content: "FACT_A \(intimateWord)"),
            PromptMessage(role: .assistant, content: "WORD_B\n[photo: WORD_C]"),
            PromptMessage(role: .user, content: "NAME_A \(intimateWord)"),
            PromptMessage(role: .user, content: "Question"),
        ]
        let turns = try XCTUnwrap(ThinkingCloud.sessionTurns(session))
        XCTAssertEqual(turns.first?.content, "FACT_A \(intimateWord)", "intimate words are not screened while he holds it on")
        XCTAssertEqual(turns.last?.content, "Question")
        XCTAssertFalse(turns.contains { $0.content.contains("NAME_A") }, "family next to a sexual word never goes")
        XCTAssertFalse(turns.contains { $0.content.contains("[photo") })
        XCTAssertNil(ThinkingCloud.sessionTurns([PromptMessage(role: .user, content: "NAME_A \(intimateWord)")]))
        XCTAssertNil(ThinkingCloud.sessionTurns([]))
    }

    func testSystemPromptKeepsCleanCharacterLinesAndFixedRules() {
        var profile = PersonaProfile()
        profile.herName = "NAME_A"
        profile.personality = "FACT_A\nFACT_B \(intimateWord)"
        profile.explicitness = "FACT_C"
        profile.appearance = "FACT_D"
        profile.sharedHistory = "FACT_G\nFACT_H \(intimateWord)"
        let prompt = ThinkingCloud.systemPrompt(profile: profile, coreSheet: "FACT_E", voiceExamples: ["FACT_F"], userName: "NAME_B")
        XCTAssertTrue(prompt.contains("NAME_A"))
        XCTAssertTrue(prompt.contains("FACT_A"))
        XCTAssertFalse(prompt.contains("FACT_B"), "an intimate line never goes out")
        XCTAssertFalse(prompt.contains("FACT_C"), "explicitness never goes out")
        XCTAssertFalse(prompt.contains("FACT_D"), "appearance never goes out")
        XCTAssertTrue(prompt.contains("FACT_E"))
        XCTAssertTrue(prompt.contains("FACT_F"))
        XCTAssertTrue(prompt.contains("FACT_G"), "clean shared-history lines go out")
        XCTAssertFalse(prompt.contains("FACT_H"), "an intimate shared-history line never goes out")
        for rule in PromptBuilder.fixedRules { XCTAssertTrue(prompt.contains(rule)) }
    }

    func testRequestBody() throws {
        let data = try ThinkingCloud.requestBody(system: "SYSTEM_A", turns: [PromptMessage(role: .user, content: "Q")])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(json["fallbacks"] as? String, "default")
        XCTAssertNil(json["temperature"], "sampling parameters are rejected on this model")
        XCTAssertNil(json["thinking"], "adaptive thinking is the default")
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["role"] as? String, "user")
        let system = try XCTUnwrap(json["system"] as? [[String: Any]])
        XCTAssertNotNil(system.first?["cache_control"])
        let headers = ThinkingCloud.headers(apiKey: "KEY_A")
        XCTAssertEqual(headers["anthropic-version"], "2026-10-21")
        XCTAssertEqual(headers["anthropic-beta"], "server-side-fallback-2026-07-01")
    }

    func testReplyParsing() throws {
        let ok = #"{"content":[{"type":"thinking","thinking":""},{"type":"text","text":"Hello "},{"type":"text","text":"there"}],"stop_reason":"end_turn"}"#
        XCTAssertEqual(try ThinkingCloud.reply(from: Data(ok.utf8)), "Hello there")
        let refused = #"{"content":[],"stop_reason":"refusal"}"#
        XCTAssertThrowsError(try ThinkingCloud.reply(from: Data(refused.utf8))) { XCTAssertEqual($0 as? ThinkingCloud.Failure, .refused) }
        let empty = #"{"content":[],"stop_reason":"end_turn"}"#
        XCTAssertThrowsError(try ThinkingCloud.reply(from: Data(empty.utf8)))
        let error = #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#
        XCTAssertEqual(ThinkingCloud.errorMessage(from: Data(error.utf8)), "invalid x-api-key")
    }
}

import XCTest
@testable import HopeCore

final class PromptBuilderTests: XCTestCase {
    func testFixedRulesAlwaysPresent() {
        let builder = PromptBuilder(contextTokens: 8192)
        let prompt = builder.systemPrompt(for: PersonaProfile())
        for rule in PromptBuilder.fixedRules {
            XCTAssertTrue(prompt.contains(rule))
        }
    }

    func testOrderIsSystemFactsSummaryThenTurns() {
        let builder = PromptBuilder(contextTokens: 8192)
        let profile = PersonaProfile(herName: "NAME_A", personality: "PERSONALITY_A")
        let turns = [PromptMessage(role: .user, content: "TURN_1"), PromptMessage(role: .assistant, content: "TURN_2")]
        let messages = builder.build(profile: profile, facts: ["FACT_A"], summary: "SUMMARY_A", turns: turns)
        XCTAssertEqual(messages.first?.role, .system)
        let system = messages[0].content
        let p = system.range(of: "PERSONALITY_A")!.lowerBound
        let f = system.range(of: "FACT_A")!.lowerBound
        let s = system.range(of: "SUMMARY_A")!.lowerBound
        XCTAssertLessThan(p, f)
        XCTAssertLessThan(f, s)
        XCTAssertEqual(messages.dropFirst().map(\.content), ["TURN_1", "TURN_2"])
    }

    func testTrimsOldestTurnsFirst() {
        let turns = (0..<200).map { i in
            PromptMessage(role: i % 2 == 0 ? .user : .assistant, content: "turn \(i) " + String(repeating: "x", count: 300))
        }
        let builder = PromptBuilder(contextTokens: 4096)
        let messages = builder.build(profile: PersonaProfile(), facts: [], summary: "", turns: turns)
        let kept = messages.dropFirst()
        XCTAssertLessThan(kept.count, 200)
        XCTAssertEqual(kept.last?.content, turns.last?.content)
        XCTAssertEqual(kept.first?.role, .user)
        let total = messages.map { PromptBuilder.estimateTokens($0.content) }.reduce(0, +)
        XCTAssertLessThanOrEqual(total, 4096 - builder.replyReserve)
    }

    func testEmptyFieldsAreLeftOut() {
        let prompt = PromptBuilder(contextTokens: 8192).systemPrompt(for: PersonaProfile(herName: "NAME_A"))
        XCTAssertFalse(prompt.contains("Your in-jokes"))
        XCTAssertTrue(prompt.contains("NAME_A"))
    }
}

final class MemoryRulesTests: XCTestCase {
    func testSummaryEveryTwentyTurns() {
        XCTAssertFalse(MemoryRules.shouldSummarize(completedTurns: 0))
        XCTAssertFalse(MemoryRules.shouldSummarize(completedTurns: 19))
        XCTAssertTrue(MemoryRules.shouldSummarize(completedTurns: 20))
        XCTAssertTrue(MemoryRules.shouldSummarize(completedTurns: 40))
    }

    func testParseFactsDropsDuplicatesAndNone() {
        let reply = "- FACT_A\n- fact_a\n* FACT_B\nnot a fact\n- NONE\n- KNOWN"
        XCTAssertEqual(MemoryRules.parseFacts(reply, known: ["known"]), ["FACT_A", "FACT_B"])
        XCTAssertEqual(MemoryRules.parseFacts("NONE", known: []), [])
    }
}

final class ModelChoiceTests: XCTestCase {
    func testPicksCompactBelowEightGB() {
        XCTAssertEqual(ModelCatalog.pick(physicalMemory: 5_900_000_000), ModelCatalog.compact)
        XCTAssertEqual(ModelCatalog.pick(physicalMemory: 7_900_000_000), ModelCatalog.standard)
    }

    func testContextFallsBackWhenTight() {
        XCTAssertEqual(LoadSettings.contextTokens(availableMemory: 7_000_000_000, modelBytes: 4_920_739_104), 8192)
        XCTAssertEqual(LoadSettings.contextTokens(availableMemory: 6_000_000_000, modelBytes: 4_920_739_104), 4096)
    }

    func testLoadDefaults() {
        let s = LoadSettings.make(availableMemory: 0, modelBytes: 0)
        XCTAssertEqual(s.temperature, 0.8)
        XCTAssertEqual(s.topP, 0.9)
        XCTAssertEqual(s.repeatPenalty, 1.1)
        XCTAssertEqual(s.contextTokens, 8192)
    }

    func testModelFilesAreQ4KM() {
        for spec in ModelCatalog.all {
            XCTAssertTrue(spec.fileName.contains("Q4_K_M"))
            XCTAssertEqual(spec.sha256.count, 64)
        }
    }
}

final class SetupInterviewTests: XCTestCase {
    func testCoversEveryProfileField() {
        XCTAssertEqual(Set(SetupInterview.steps.map(\.field)), Set(PersonaProfile.Field.allCases))
        XCTAssertNil(SetupInterview.nextStep(after: SetupInterview.steps.count))
    }
}

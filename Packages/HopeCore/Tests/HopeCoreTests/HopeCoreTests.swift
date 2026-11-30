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

final class ImagePromptTests: XCTestCase {
    func testAdultPrefixAlwaysFirst() {
        guard case .ok(let prompt, let negative) = ImagePrompt.build(appearance: "LOOK_A", scene: "SCENE_A") else {
            return XCTFail("refused")
        }
        XCTAssertTrue(prompt.hasPrefix(ImagePrompt.adultPrefix))
        XCTAssertTrue(prompt.contains("LOOK_A"))
        XCTAssertTrue(prompt.contains("SCENE_A"))
        XCTAssertTrue(negative.contains("child"))
        XCTAssertTrue(negative.contains("teen"))
    }

    func testRefusesMinorTermsAndAges() {
        for text in ["a teen at the beach", "TEENAGER", "she is 16 years old", "a 15-year-old", "aged 12", "17yo", "schoolgirl outfit"] {
            XCTAssertEqual(ImagePrompt.build(appearance: "", scene: text), .refused, text)
            XCTAssertEqual(ImagePrompt.build(appearance: text, scene: "SCENE_A"), .refused, text)
        }
    }

    func testAllowsAdultAges() {
        for text in ["she is 34 years old", "aged 29", "a 41-year-old"] {
            XCTAssertNotEqual(ImagePrompt.build(appearance: text, scene: "SCENE_A"), .refused, text)
        }
    }

    func testExtractsPhotoMarker() {
        let (text, photo) = ImagePrompt.extractMarker("TEXT_A\n[photo: SCENE_A]")
        XCTAssertEqual(text, "TEXT_A")
        XCTAssertEqual(photo, "SCENE_A")
        XCTAssertNil(ImagePrompt.extractMarker("TEXT_A").photo)
    }

    func testImageCatalogSizes() {
        XCTAssertLessThan(ImageModelCatalog.sd15.sizeBytes, 1_100_000_000)
        XCTAssertTrue(ImageModelCatalog.sd15.files.contains { $0.path.hasPrefix("Unet.mlmodelc/") })
        XCTAssertTrue(ImageModelCatalog.sdxl.files.contains { $0.path.hasPrefix("UnetChunk1.mlmodelc/") })
        XCTAssertFalse(ImageModelCatalog.canUseSDXL(physicalMemory: 5_900_000_000))
    }
}

final class StreamThrottleTests: XCTestCase {
    func testFirstTokenPublishesImmediately() {
        var throttle = StreamThrottle(interval: 0.066)
        XCTAssertEqual(throttle.add("Hi", at: 10.0), "Hi")
    }

    func testTokensInsideIntervalAreBatched() {
        var throttle = StreamThrottle(interval: 0.066)
        _ = throttle.add("a", at: 0)
        XCTAssertNil(throttle.add("b", at: 0.01))
        XCTAssertNil(throttle.add("c", at: 0.05))
        XCTAssertEqual(throttle.add("d", at: 0.07), "bcd")
        XCTAssertFalse(throttle.hasPending)
    }

    func testFlushReturnsTheRemainderOnce() {
        var throttle = StreamThrottle(interval: 0.066)
        _ = throttle.add("a", at: 0)
        _ = throttle.add("b", at: 0.02)
        XCTAssertEqual(throttle.flush(), "b")
        XCTAssertEqual(throttle.flush(), "")
    }

    func testNothingIsLost() {
        var throttle = StreamThrottle(interval: 0.066)
        let tokens = (0..<200).map { "t\($0) " }
        var out = ""
        for (i, token) in tokens.enumerated() {
            if let chunk = throttle.add(token, at: Double(i) * 0.012) { out += chunk }
        }
        out += throttle.flush()
        XCTAssertEqual(out, tokens.joined())
    }
}

final class VisionPromptTests: XCTestCase {
    func testAdultAgesPassAndAgesLineIsRemoved() {
        XCTAssertEqual(VisionPrompt.check("AGES: 34, 41\nTwo people at a table."), .ok("Two people at a table."))
    }

    func testNoPeoplePasses() {
        XCTAssertEqual(VisionPrompt.check("AGES: none\nA mug on a desk."), .ok("A mug on a desk."))
    }

    func testAnyAgeUnder18IsRefused() {
        XCTAssertEqual(VisionPrompt.check("AGES: 30, 12\nPeople in a room."), .refused)
        XCTAssertEqual(VisionPrompt.check("AGES: 16-20\nA person outside."), .refused)
    }

    func testMinorWordsAnywhereAreRefused() {
        XCTAssertEqual(VisionPrompt.check("AGES: 35\nA woman and a child in a park."), .refused)
        XCTAssertEqual(VisionPrompt.check("AGES: teen\nA person."), .refused)
        XCTAssertEqual(VisionPrompt.check("A teenager on a bench."), .refused)
    }

    func testEmptyIsRefused() {
        XCTAssertEqual(VisionPrompt.check("   "), .refused)
        XCTAssertEqual(VisionPrompt.check("AGES: none"), .refused)
    }

    func testTurnText() {
        XCTAssertEqual(VisionPrompt.turnText(message: "hi", photoDescription: nil), "hi")
        XCTAssertTrue(VisionPrompt.turnText(message: "", photoDescription: "A mug.").contains("A mug."))
        XCTAssertTrue(VisionPrompt.turnText(message: "look", photoDescription: "A mug.").hasPrefix("look\n\n"))
    }

    func testCatalogFiles() {
        let spec = VisionCatalog.current
        XCTAssertEqual(spec.model.repo, spec.projector.repo)
        XCTAssertTrue(spec.projector.fileName.hasPrefix("mmproj-"))
        XCTAssertEqual(spec.sizeBytes, 3_341_145_408)
    }
}

final class LookReferenceTests: XCTestCase {
    func testStrengthRange() {
        XCTAssertEqual(LookReference.strength(closeness: 0), 0.70, accuracy: 0.0001)
        XCTAssertEqual(LookReference.strength(closeness: 1), 0.55, accuracy: 0.0001)
        XCTAssertEqual(LookReference.strength(closeness: 5), 0.55, accuracy: 0.0001)
        XCTAssertEqual(LookReference.strength(closeness: -1), 0.70, accuracy: 0.0001)
    }

    func testOnlySD15SupportsReference() {
        XCTAssertTrue(ImageModelCatalog.sd15.supportsReference)
        XCTAssertFalse(ImageModelCatalog.sdxl.supportsReference)
    }

    func testReferenceStyleAndNegative() {
        guard case .ok(let prompt, let negative) = ImagePrompt.build(appearance: "", scene: "", hasReference: true) else {
            return XCTFail("expected ok")
        }
        XCTAssertTrue(prompt.hasPrefix(ImagePrompt.adultPrefix))
        XCTAssertTrue(prompt.contains(ImagePrompt.referenceStyle))
        XCTAssertTrue(negative.contains("harsh lighting"))
        XCTAssertTrue(negative.contains("teen"))
    }
}

final class PhotoIntentTests: XCTestCase {
    func testRecognisesRequests() {
        for text in [
            "Send me a pic", "can I see a photo of you?", "selfie?", "take a selfie for me",
            "I want a picture", "show me you", "let me see you", "Pic?", "could you send a photo",
            "show me what you're wearing", "I'd love a photo of you right now", "send another pic",
        ] {
            XCTAssertTrue(PhotoIntent.isRequest(text), text)
        }
    }

    func testIgnoresNonRequests() {
        for text in [
            "Don't send a photo", "no more pics tonight", "I took a photo of the sunset yesterday",
            "how was your day?", "stop sending selfies", "I saw that movie", "see you later",
        ] {
            XCTAssertFalse(PhotoIntent.isRequest(text), text)
        }
    }
}

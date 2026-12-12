import XCTest
import CoreGraphics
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

    func testRelationshipWordDefaultsToWifeAndFollowsHisEntry() {
        let builder = PromptBuilder(contextTokens: 8192)
        XCTAssertTrue(builder.systemPrompt(for: PersonaProfile(herName: "NAME_A")).contains("You are NAME_A, Graham's wife, talking"))
        let partner = builder.systemPrompt(for: PersonaProfile(herName: "NAME_A", relationship: " girlfriend "))
        XCTAssertTrue(partner.contains("You are NAME_A, Graham's girlfriend, talking"))
        XCTAssertFalse(partner.contains("wife"))
    }

    func testOldProfilesDecodeWithAnEmptyRelationship() throws {
        let old = #"{"herName":"NAME_A","appearance":"FACT_A"}"#.data(using: .utf8)!
        let profile = try JSONDecoder().decode(PersonaProfile.self, from: old)
        XCTAssertEqual(profile.relationship, "")
        XCTAssertEqual(profile.relationshipWord, "wife")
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
        XCTAssertEqual(LoadSettings.contextTokens(availableMemory: 6_300_000_000, modelBytes: 4_920_739_104), 8192)
    }

    func testLoadDefaults() {
        let s = LoadSettings.make(availableMemory: 0, modelBytes: 0)
        XCTAssertEqual(s.temperature, 0.8)
        XCTAssertEqual(s.topP, 0.9)
        XCTAssertEqual(s.repeatPenalty, 1.1)
        XCTAssertEqual(s.contextTokens, 8192)
    }

    func testModelFilesArePinned() {
        for spec in ModelCatalog.all {
            XCTAssertTrue(spec.fileName.contains("Q4_K_M") || spec.fileName.contains("IQ4_XS"))
            XCTAssertEqual(spec.sha256.count, 64)
        }
        XCTAssertTrue(ModelCatalog.standard.fileName.contains("8B") && ModelCatalog.standard.fileName.contains("IQ4_XS"))
        XCTAssertEqual(ModelCatalog.upgrade(from: ModelCatalog.legacyStandard.fileName), ModelCatalog.standard)
        XCTAssertNil(ModelCatalog.upgrade(from: ModelCatalog.standard.fileName))
        XCTAssertNil(ModelCatalog.upgrade(from: ModelCatalog.compact.fileName))
    }

    func testIQ4XSGets8192UnderASixGBLimit() {
        XCTAssertEqual(LoadSettings.contextTokens(availableMemory: 6_000_000_000, modelBytes: ModelCatalog.standard.sizeBytes), 8192)
        XCTAssertEqual(LoadSettings.contextTokens(availableMemory: 6_000_000_000, modelBytes: ModelCatalog.legacyStandard.sizeBytes), 4096)
    }
}

final class SetupInterviewTests: XCTestCase {
    func testCoversEveryProfileField() {
        XCTAssertEqual(Set(SetupInterview.steps.map(\.field)), Set(PersonaProfile.Field.allCases))
        XCTAssertNil(SetupInterview.nextStep(after: SetupInterview.steps.count))
    }

    func testProgressLabelCountsFromOneAndEndsAfterTheLastQuestion() {
        XCTAssertEqual(SetupInterview.progressLabel(answered: 0), "Question 1 of \(SetupInterview.steps.count)")
        XCTAssertEqual(SetupInterview.progressLabel(answered: 2), "Question 3 of \(SetupInterview.steps.count)")
        XCTAssertNil(SetupInterview.progressLabel(answered: SetupInterview.steps.count))
    }

    func testOnlySomeQuestionsCanBeSkippedAndNeverHerName() {
        XCTAssertFalse(SetupInterview.steps[0].optional)
        XCTAssertTrue(SetupInterview.steps.contains { $0.optional })
        XCTAssertTrue(SetupInterview.steps.contains { !$0.optional })
    }

    func testClosingLinePointsToARealScreen() {
        XCTAssertFalse(SetupInterview.closing.contains("Settings"))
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
    func testHisPhotoOnlyRefusesAMinorInASexualOrIntimateSetting() {
        let park = "AGES: 35, 8\nA man and a child in a park."
        XCTAssertEqual(VisionPrompt.checkSent(park, intimate: false), .ok("A man and a child in a park."))
        XCTAssertEqual(VisionPrompt.checkSent(park, intimate: true), .refused)
        XCTAssertEqual(VisionPrompt.checkSent("AGES: teen\nA naked person.", intimate: false), .refused)
        XCTAssertEqual(VisionPrompt.checkSent("AGES: 30\nA naked person.", intimate: true), .ok("A naked person."))
        XCTAssertEqual(VisionPrompt.checkSent("  ", intimate: false), .refused)
        // "Baby blue" and "young woman, 25" are not minors.
        XCTAssertEqual(VisionPrompt.checkSent("AGES: young woman, 25\nA woman in a baby blue top.", intimate: true),
                       .ok("A woman in a baby blue top."))
    }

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
        XCTAssertEqual(LookReference.strength(closeness: 0), 0.82, accuracy: 0.0001)
        XCTAssertEqual(LookReference.strength(closeness: 1), 0.68, accuracy: 0.0001)
        XCTAssertEqual(LookReference.strength(closeness: 5), 0.68, accuracy: 0.0001)
        XCTAssertEqual(LookReference.strength(closeness: -1), 0.82, accuracy: 0.0001)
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
        XCTAssertTrue(negative.contains("bad anatomy"))
        XCTAssertTrue(negative.contains("teen"))
    }
}

final class PhotoIntentTests: XCTestCase {
    func testRecognisesRequests() {
        for text in [
            "Send me a pic", "can I see a photo of you?", "selfie?", "take a selfie for me",
            "I want a picture", "show me you", "let me see you", "Pic?", "could you send a photo",
            "show me what you're wearing", "I'd love a photo of you right now", "send another pic",
            "don't be shy, send me a pic", "Don't be shy, send a pic", "stop teasing and send a photo",
            "selfie", "a selfie for me", "pic of you", "never mind that, show me",
        ] {
            XCTAssertTrue(PhotoIntent.isRequest(text), text)
        }
    }

    func testIgnoresNonRequests() {
        for text in [
            "Don't send a photo", "no more pics tonight", "I took a photo of the sunset yesterday",
            "how was your day?", "stop sending selfies", "I saw that movie", "see you later",
            "I don't want a photo", "nice pic", "love that photo", "never send selfies",
        ] {
            XCTAssertFalse(PhotoIntent.isRequest(text), text)
        }
    }
}

final class ImageFramingTests: XCTestCase {
    /// Long neutral filler, standing in for a detailed appearance and scene.
    private let longAppearance = Array(repeating: "LOOKWORD", count: 80).joined(separator: " ")
    private let longScene = Array(repeating: "SCENEWORD", count: 60).joined(separator: " ")

    private func prompt(_ request: String?, scene: String? = nil, appearance: String? = nil) -> (String, String) {
        guard case .ok(let prompt, let negative) = ImagePrompt.build(
            appearance: appearance ?? longAppearance, scene: scene ?? longScene, request: request
        ) else {
            XCTFail("refused")
            return ("", "")
        }
        return (prompt, negative)
    }

    func testRequestFramingSurvivesIntoTokenizedPrompt() {
        let (text, _) = prompt("Can you send me a full body pic at the beach in a red dress?")
        let tokens = ImagePrompt.clipTokens(text)
        XCTAssertLessThanOrEqual(tokens.count, ImagePrompt.clipBudget)
        let kept = tokens.prefix(ImagePrompt.clipBudget).joined(separator: " ")
        for word in ["adult", "full", "body", "beach", "red", "dress"] {
            XCTAssertTrue(kept.contains(word), "\(word) was cut: \(kept)")
        }
        XCTAssertTrue(text.hasPrefix(ImagePrompt.adultPrefix))
    }

    func testHerLookComesFirstAndIsNotCutToEighteen() {
        let look = Array(repeating: "LOOKWORD", count: 30).joined(separator: " ")
        let (text, _) = prompt("send me a pic at the beach", appearance: look)
        // Framing comes first (right after the adult prefix), then her look.
        let after = text.dropFirst(ImagePrompt.adultPrefix.count + 2)
        XCTAssertTrue(after.hasPrefix(ImagePrompt.Framing.fullBody.keywords + ", LOOKWORD"), text)
        XCTAssertGreaterThan(text.components(separatedBy: "LOOKWORD").count - 1, 18)
        XCTAssertLessThanOrEqual(text.components(separatedBy: "LOOKWORD").count - 1, ImagePrompt.appearanceCap)
        XCTAssertTrue(text.contains("beach"))
        XCTAssertTrue(text.contains("full body"))
        XCTAssertLessThanOrEqual(ImagePrompt.clipTokens(text).count, ImagePrompt.clipBudget)
    }

    func testWAIIllustriousSpec() {
        let wai = ImageModelCatalog.wai17
        XCTAssertTrue(wai.isXL)
        XCTAssertTrue(wai.supportsReference)
        XCTAssertEqual(wai.imageSize, 1024)
        XCTAssertTrue(wai.files.contains { $0.path == "UnetChunk1.mlmodelc/weights/weight.bin" && $0.sha256?.count == 64 })
        XCTAssertTrue(wai.files.contains { $0.path == "LICENSE.md" })
        XCTAssertEqual(wai.remotePath(wai.files[0]), wai.files[0].path)
        XCTAssertEqual(ImageModelCatalog.sdxl.remotePath(ImageModelCatalog.sdxl.files[0]).components(separatedBy: "/").first, ImageModelCatalog.sdxl.remoteFolder)
        XCTAssertEqual(ImageModelCatalog.spec(.wai17), wai)
        XCTAssertEqual(Set(ImageModelSpec.Kind.allCases), [.sd15, .sdxl, .wai17, .privateModel, .character])
    }

    func testNegativeKeepsAnatomyTerms() {
        let negative = ImagePrompt.negative(for: .fullBody, illustrated: true)
        for term in ["bad anatomy", "extra limbs", "fused fingers"] { XCTAssertTrue(negative.contains(term), term) }
        XCTAssertTrue(ImageModelCatalog.all.allSatisfy { $0.karras && $0.stepCount >= 20 })
    }

    func testIllustratedPromptKeepsAdultRules() {
        guard case .ok(let prompt, let negative) = ImagePrompt.build(appearance: "LOOK_A", scene: "SCENE_A", illustrated: true) else {
            return XCTFail("refused")
        }
        XCTAssertTrue(prompt.hasPrefix(ImagePrompt.adultPrefix + ", " + ImagePrompt.illustratedAdultTags + ", "
                                       + ImagePrompt.Framing.fullBody.keywords + ", LOOK_A"), prompt)
        XCTAssertTrue(prompt.contains("masterpiece"))
        XCTAssertTrue(negative.hasPrefix("child, children, kid, teen"))
        XCTAssertTrue(negative.contains("chibi"))
        XCTAssertLessThanOrEqual(ImagePrompt.clipTokens(negative).count, ImagePrompt.clipBudget)
        XCTAssertEqual(ImagePrompt.build(appearance: "", scene: "a teen", illustrated: true), .refused)
    }

    func testWaistUpRequest() {
        let (text, _) = prompt("waist up selfie in the kitchen")
        XCTAssertEqual(ImagePrompt.framing(request: "waist up selfie in the kitchen", scene: ""), .waistUp)
        XCTAssertTrue(ImagePrompt.clipTokens(text).joined(separator: " ").contains("waist up"))
        XCTAssertTrue(text.contains("kitchen"))
    }

    func testNoHeadshotWordsUnlessAsked() {
        let (text, negative) = prompt("send me a pic in your new jacket", scene: "standing by the window in a denim jacket")
        for word in ["portrait", "headshot", "close-up", "closeup"] {
            XCTAssertFalse(text.lowercased().contains(word), word)
        }
        XCTAssertTrue(text.contains("full body"))
        XCTAssertTrue(negative.contains("headshot"))
    }

    func testCloseUpOnlyWhenAsked() {
        XCTAssertEqual(ImagePrompt.framing(request: "a close-up of your smile", scene: ""), .closeUp)
        XCTAssertEqual(ImagePrompt.framing(request: nil, scene: ""), .fullBody)
        XCTAssertEqual(ImagePrompt.framing(request: "full body please", scene: "close-up of her face"), .fullBody)
        let (_, negative) = prompt("a close-up of your smile")
        XCTAssertFalse(negative.contains("headshot"))
    }

    func testNegativeFitsAndKeepsMinorTermsFirst() {
        let negative = ImagePrompt.negative(for: .fullBody)
        XCTAssertLessThanOrEqual(ImagePrompt.clipTokens(negative).count, ImagePrompt.clipBudget)
        XCTAssertTrue(negative.hasPrefix("child, children, kid, teen"))
    }

    func testPetNameIsNotAMinorButMinorsStillAre() {
        XCTAssertNotEqual(ImagePrompt.build(appearance: "", scene: "", request: "send me a pic, baby"), .refused)
        XCTAssertEqual(ImagePrompt.build(appearance: "", scene: "", request: "a pic with a teenager"), .refused)
    }

    func testRequestTermsDropFiller() {
        XCTAssertEqual(ImagePrompt.requestTerms("Can you send me a pic of you at the beach?"), "at beach")
    }

    func testReferencePickedOnlyForMatchingFraming() {
        let refs = [
            LookRef(fileName: "a", framing: .closeUp),
            LookRef(fileName: "b", framing: .fullBody),
            LookRef(fileName: "c", framing: .fullBody),
            LookRef(fileName: "d"),
        ]
        XCTAssertEqual(LookReference.pick(refs, for: .closeUp, seed: 7)?.fileName, "a")
        XCTAssertNil(LookReference.pick(refs, for: .waistUp, seed: 7))
        XCTAssertEqual(LookReference.pick(refs, for: .fullBody, seed: 2)?.fileName, "b")
        XCTAssertEqual(LookReference.pick(refs, for: .fullBody, seed: 3)?.fileName, "c")
        XCTAssertNil(LookReference.pick([LookRef(fileName: "d")], for: .fullBody, seed: 1))
    }

    func testFramingTagParsing() {
        XCTAssertEqual(VisionPrompt.framingTag("AGES: 29\nFRAMING: full-body"), .fullBody)
        XCTAssertEqual(VisionPrompt.framingTag("AGES: 29\n**FRAMING:** waist-up"), .waistUp)
        XCTAssertEqual(VisionPrompt.framingTag("AGES: 29\nFRAMING: close-up"), .closeUp)
        XCTAssertNil(VisionPrompt.framingTag("AGES: 29"))
    }

    func testCombinedAgesCheckedForEveryPhoto() {
        XCTAssertEqual(VisionPrompt.check("AGES: 27, 16, 28\nShe has long hair."), .refused)
        XCTAssertEqual(VisionPrompt.check("AGES: 27, 26, 28\nShe has long hair."), .ok("She has long hair."))
    }
}

final class VisionImageTests: XCTestCase {
    /// A generated test pattern: 16-bit Display P3 RGBA with transparency, larger than the vision model's size.
    private func syntheticImage(width: Int, height: Int) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 0.5))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
        return context.makeImage()!
    }

    func testNormalizesToEightBitRGBWithinGemmaSize() throws {
        let source = syntheticImage(width: 3000, height: 2000)
        XCTAssertEqual(source.bitsPerComponent, 16)
        let image = try XCTUnwrap(VisionImage.normalize(source))
        XCTAssertEqual(image.bitsPerComponent, 8)
        XCTAssertEqual(max(image.width, image.height), VisionImage.gemmaSide)
        XCTAssertEqual(image.width, 896)
        XCTAssertEqual(image.height, 597)
        XCTAssertFalse([.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo))
    }

    func testSmallImagesAreNotUpscaled() throws {
        let image = try XCTUnwrap(VisionImage.normalize(syntheticImage(width: 300, height: 400)))
        XCTAssertEqual(image.width, 300)
        XCTAssertEqual(image.height, 400)
    }

    func testRGBBytesArePackedForMtmd() throws {
        let image = try XCTUnwrap(VisionImage.normalize(syntheticImage(width: 64, height: 32)))
        let rgb = try XCTUnwrap(VisionImage.rgbBytes(image))
        XCTAssertEqual(rgb.bytes.count, 64 * 32 * 3)
        // Right half is opaque orange.
        let i = (16 * 64 + 60) * 3
        XCTAssertGreaterThan(rgb.bytes[i], 240)
        XCTAssertLessThan(rgb.bytes[i + 2], 20)
    }

    func testGemmaPromptHasExactlyOneMarker() {
        let prompt = VisionPrompt.gemmaPrompt(instruction: VisionPrompt.instruction, marker: "<__media__>")
        XCTAssertEqual(prompt.components(separatedBy: "<__media__>").count, 2)
        XCTAssertTrue(prompt.hasSuffix("<start_of_turn>model\n"))
    }
}

final class PhotoMarkerTests: XCTestCase {
    func testEveryDescriptionFormIsHidden() {
        let forms = [
            "TEXT_A [photo: SCENE_A]",
            "TEXT_A (image: SCENE_A)",
            "TEXT_A\n[Photo description: SCENE_A]",
            "TEXT_A\n*sends you a selfie: SCENE_A*",
            "TEXT_A\nPhoto: SCENE_A",
            "TEXT_A [photo: SCENE_A",
        ]
        for form in forms {
            let (text, photo) = ImagePrompt.extractMarker(form)
            XCTAssertEqual(text, "TEXT_A", form)
            XCTAssertNotNil(photo, form)
            XCTAssertTrue(photo!.contains("SCENE_A"), form)
        }
    }

    func testLookingAtHisPhotoIsNotSendingOne() {
        let (text, photo) = ImagePrompt.extractMarker("TEXT_A *looks at your photo*")
        XCTAssertEqual(text, "TEXT_A")
        XCTAssertNil(photo)
    }

    func testPlainActionsStay() {
        XCTAssertEqual(ImagePrompt.extractMarker("*smiles* TEXT_A").text, "*smiles* TEXT_A")
        XCTAssertEqual(ImagePrompt.extractMarker("*smiles* love that photo").text, "*smiles* love that photo")
    }

    func testHalfWrittenMarkerHiddenWhileStreaming() {
        XCTAssertEqual(ImagePrompt.visibleWhileStreaming("TEXT_A [pho"), "TEXT_A")
        XCTAssertEqual(ImagePrompt.visibleWhileStreaming("TEXT_A [photo: SCENE"), "TEXT_A")
        XCTAssertEqual(ImagePrompt.visibleWhileStreaming("TEXT_A *sm"), "TEXT_A")
        XCTAssertEqual(ImagePrompt.visibleWhileStreaming("TEXT_A *smiles*"), "TEXT_A *smiles*")
    }

    func testCaptionCleanedToOneShortLine() {
        XCTAssertEqual(ImagePrompt.cleanCaption("\"CAPTION_A\" [photo: SCENE_A]\nmore"), "CAPTION_A")
        XCTAssertNil(ImagePrompt.cleanCaption("[photo: SCENE_A]"))
    }
}

final class PromptFitTests: XCTestCase {
    /// Stand-in tokenizer: one token per word plus a fixed template overhead per message.
    private func words(_ messages: [PromptMessage]) -> Int {
        messages.reduce(0) { $0 + 5 + $1.content.split(whereSeparator: \.isWhitespace).count }
    }

    private func turns(_ n: Int) -> [PromptMessage] {
        (0..<n).map { i in
            PromptMessage(role: i % 2 == 0 ? .user : .assistant, content: "TURN_\(i) " + String(repeating: "WORD ", count: 20))
        }
    }

    private let system = PromptMessage(role: .system, content: "RULES_A\n\nThings you remember:\n- FACT_A\n- FACT_B\n\nThe story so far:\n" + String(repeating: "SUMMARY ", count: 100))

    func testUntouchedWhenItFits() {
        let prompt = [system] + turns(3)
        XCTAssertEqual(PromptFit.fit(prompt, limit: 10_000, count: words), prompt)
    }

    func testOldestTurnsGoFirstAndLastMessageStays() throws {
        let prompt = [system] + turns(21)
        let fitted = try XCTUnwrap(PromptFit.fit(prompt, limit: 300, count: words))
        XCTAssertLessThanOrEqual(words(fitted), 300)
        XCTAssertEqual(fitted.first, system)
        XCTAssertEqual(fitted.last, prompt.last)
        XCTAssertEqual(fitted[1].role, .user)
        XCTAssertTrue(fitted.count < prompt.count)
    }

    func testThenSummaryThenFacts() throws {
        let prompt = [system] + turns(1)
        let fitted = try XCTUnwrap(PromptFit.fit(prompt, limit: 40, count: words))
        XCTAssertLessThanOrEqual(words(fitted), 40)
        XCTAssertTrue(fitted[0].content.hasPrefix("RULES_A"))
        XCTAssertFalse(fitted[0].content.contains("SUMMARY SUMMARY SUMMARY SUMMARY SUMMARY SUMMARY"))
        XCTAssertEqual(fitted.last, prompt.last)
    }

    func testFactsDroppedOldestFirst() {
        let s = "RULES_A\n\nThings you remember:\n- FACT_A\n- FACT_B"
        XCTAssertEqual(PromptFit.dropOldestFact(s), "RULES_A\n\nThings you remember:\n- FACT_B")
        XCTAssertEqual(PromptFit.dropOldestFact("RULES_A\n\nThings you remember:\n- FACT_B"), "RULES_A")
    }

    func testPromptPlusReplyNeverExceedsContext() {
        let limit = PromptFit.promptLimit(contextTokens: 4096)
        XCTAssertEqual(limit + PromptFit.replyTokens + PromptFit.margin, 4096)
        let prompt = [system] + turns(400)
        let fitted = PromptFit.fit(prompt, limit: limit, count: words)!
        XCTAssertLessThanOrEqual(words(fitted) + PromptFit.replyTokens, 4096)
    }

    func testImpossibleIsNil() {
        XCTAssertNil(PromptFit.fit([PromptMessage(role: .user, content: "A")], limit: 2, count: words))
    }

    func testTrimCountsLogarithmicallyNotPerTurn() {
        var calls = 0
        let prompt = [system] + turns(401)
        let fitted = PromptFit.fit(prompt, limit: 2000, count: { calls += 1; return self.words($0) })
        XCTAssertNotNil(fitted)
        XCTAssertLessThan(calls, 15)
        XCTAssertLessThanOrEqual(words(fitted!), 2000)
    }

    func testCutIsInWholeStepsSoTheStartStaysPut() {
        // Adding one exchange at a time keeps the same first turn until a whole step has to go.
        var starts: [String] = []
        for n in stride(from: 201, through: 215, by: 2) {
            let fitted = PromptFit.fit([system] + turns(n), limit: 2000, count: words)!
            starts.append(fitted[1].content)
        }
        XCTAssertLessThanOrEqual(Set(starts).count, 3, "\(starts)")
        var builtStarts: [String] = []
        for n in stride(from: 301, through: 315, by: 2) {
            let built = PromptBuilder(contextTokens: 4096).build(profile: PersonaProfile(), facts: [], summary: "", turns: turns(n))
            XCTAssertEqual(built[1].role, .user)
            XCTAssertEqual(built.last?.content, turns(n).last?.content)
            builtStarts.append(built[1].content)
        }
        XCTAssertLessThanOrEqual(Set(builtStarts).count, 3, "\(builtStarts)")
    }
}

final class CaptionOverlayTests: XCTestCase {
    func testTextNeverReachesTheImagePrompt() {
        let request = "full body at the beach with a caption \"CAPTION_A\""
        guard case .ok(let prompt, _) = ImagePrompt.build(appearance: "", scene: "SCENE_A", request: request) else {
            return XCTFail("refused")
        }
        XCTAssertFalse(prompt.lowercased().contains("caption"))
        XCTAssertFalse(prompt.contains("CAPTION_A"))
        XCTAssertTrue(prompt.contains("beach"))
    }

    func testSaysPhrasesRemoved() {
        XCTAssertEqual(ImagePrompt.withoutText("waist up in a cafe, that says WORD_A"), "waist up in a cafe")
        XCTAssertEqual(ImagePrompt.withoutText("in a red dress with the words WORD_A"), "in a red dress")
    }

    func testMinorCheckStillSeesCaptionText() {
        XCTAssertEqual(ImagePrompt.build(appearance: "", scene: "SCENE_A", request: "with a caption \"teen\""), .refused)
    }

    func testVerbatimKeepsHisWords() {
        XCTAssertEqual(CaptionOverlay.verbatim("  \"CAPTION_A, word_b!\"  "), "CAPTION_A, word_b!")
        XCTAssertEqual(CaptionOverlay.verbatim(String(repeating: "A", count: 300)).count, CaptionOverlay.maxLength)
    }

    func testFontShrinksWithMoreWords() {
        let short = CaptionOverlay.startingFontSize(width: 512, text: "A B")
        let long = CaptionOverlay.startingFontSize(width: 512, text: "A B C D E F G H I J K L")
        XCTAssertGreaterThan(short, long)
        XCTAssertGreaterThanOrEqual(long, 512 * 0.045)
    }
}

final class PhotoIntentMoreTests: XCTestCase {
    func testMoreRequestsAreCaught() {
        for text in [
            "send me one", "send another", "show me your new dress", "let me see", "show me",
            "what are you wearing? show me", "can I see what you're wearing", "pic pls", "selfie?",
            "Send me a picture of you at the beach", "I want a photo", "lemme see that outfit",
        ] {
            XCTAssertTrue(PhotoIntent.isRequest(text), text)
        }
    }

    func testNonRequestsStayText() {
        for text in [
            "show me how to do it", "what are you wearing tonight", "don't send a pic", "I saw a photo of a cat online",
            "let me see what you mean", "no more selfies",
        ] {
            XCTAssertFalse(PhotoIntent.isRequest(text), text)
        }
    }

    func testPhotoReplyHasDescriptionAndCaption() {
        let parsed = ImagePrompt.parsePhotoReply("PHOTO: waist up, SCENE_A\nTEXT: CAPTION_A")
        XCTAssertEqual(parsed.scene, "waist up, SCENE_A")
        XCTAssertEqual(parsed.caption, "CAPTION_A")
        let bare = ImagePrompt.parsePhotoReply("full body, SCENE_B")
        XCTAssertEqual(bare.scene, "full body, SCENE_B")
        XCTAssertNil(bare.caption)
        XCTAssertNil(ImagePrompt.parsePhotoReply("PHOTO: SCENE_A\nTEXT: a teen").caption)
    }

    func testHerDescriptionsOfPhotosAreCaught() {
        for reply in ["Here's a selfie of me in the kitchen", "*sends you a pic*", "In this photo I'm on the couch",
                      "I took a quick pic for you", "here is my photo"] {
            XCTAssertTrue(PhotoIntent.describesPhoto(reply), reply)
        }
        for reply in ["I love that photo you sent", "Tell me about your day", "*smiles*"] {
            XCTAssertFalse(PhotoIntent.describesPhoto(reply), reply)
        }
    }
}

final class ComicsTests: XCTestCase {
    func testLayoutsHaveTheirPanelCountsAndStayOnThePage() {
        for layout in Comics.Layout.allCases {
            let frames = layout.frames()
            XCTAssertEqual(frames.count, layout.panelCount, layout.rawValue)
            XCTAssertEqual(layout.rows.reduce(0, +), layout.panelCount)
            for f in frames {
                XCTAssertGreaterThan(f.width, 0)
                XCTAssertGreaterThanOrEqual(f.x, 0)
                XCTAssertLessThanOrEqual(f.x + f.width, 1.0001)
                XCTAssertLessThanOrEqual(f.y + f.height, 1.0001)
            }
        }
        XCTAssertEqual(Comics.Layout.splash.frames().first!.width, 0.96, accuracy: 0.0001)
    }

    func testScriptParsing() {
        let text = """
        Here you go:
        PANEL 1 | FRAMING: full-body | SCENE: SCENE_A | SPEAKER: NAME_A | DIALOGUE: LINE_A | CAPTION: none
        **PANEL 2** | FRAMING: close-up | SCENE: SCENE_B | SPEAKER: none | DIALOGUE: none | CAPTION: CAPTION_B
        """
        let panels = Comics.parseScript(text)
        XCTAssertEqual(panels.count, 2)
        XCTAssertEqual(panels[0].framing, .fullBody)
        XCTAssertEqual(panels[0].scene, "SCENE_A")
        XCTAssertEqual(panels[0].dialogue, "LINE_A")
        XCTAssertEqual(panels[0].caption, "")
        XCTAssertEqual(panels[1].framing, .closeUp)
        XCTAssertEqual(panels[1].speaker, "")
        XCTAssertEqual(panels[1].caption, "CAPTION_B")
    }

    func testPageAlwaysHasLayoutPanelCount() {
        var page = Comics.Page(layout: .four)
        XCTAssertEqual(page.panels.count, 4)
        page.layout = .two
        page.fitPanels()
        XCTAssertEqual(page.panels.count, 2)
    }

    func testMinorsRefusedAnywhereInAPanel() {
        XCTAssertTrue(Comics.mentionsMinor(Comics.Panel(scene: "SCENE_A", dialogue: "a teenager")))
        XCTAssertFalse(Comics.mentionsMinor(Comics.Panel(scene: "SCENE_A", dialogue: "LINE_A, babe")))
    }

    func testPanelSceneDescribesOthersAsAdults() {
        let other = Comics.Character(name: "NAME_B", look: "LOOK_B")
        let scene = Comics.panelScene(Comics.Panel(scene: "NAME_B at a bar"), others: [other])
        // Their gender stays with them (no gender words in the look: a man by default).
        XCTAssertTrue(scene.contains("an adult man (LOOK_B)"), scene)
        XCTAssertFalse(scene.contains("NAME_B"))
        let woman = Comics.Character(name: "NAME_C", look: "LOOK_C", gender: .woman)
        XCTAssertTrue(Comics.panelScene(Comics.Panel(scene: "NAME_C at a bar"), others: [woman]).contains("an adult woman (LOOK_C)"))
    }
}

final class RoomsTests: XCTestCase {
    func testDefaultRooms() {
        XCTAssertEqual(Rooms.defaultNames, ["Bedroom", "Kitchen", "Living Room"])
        XCTAssertEqual(Rooms.maxPhotos, 5)
        XCTAssertNil(Rooms.noteLine(name: nil, mood: "FACT_A"))
        XCTAssertNil(Rooms.noteLine(name: "  ", mood: "FACT_A"))
        XCTAssertEqual(Rooms.noteLine(name: "Kitchen", mood: ""), "Right now you are both in the kitchen.")
        XCTAssertEqual(Rooms.noteLine(name: "Kitchen", mood: " FACT_A\nFACT_B "),
                       "Right now you are both in the kitchen. The mood in this room: FACT_A FACT_B.")
        XCTAssertEqual(Rooms.cleanMood(String(repeating: "a", count: 300)).count, 160)
        XCTAssertTrue((Rooms.strongest...Rooms.loosest).contains(Rooms.defaultStrength))
        XCTAssertGreaterThanOrEqual(Rooms.strongest, 0.55)
        XCTAssertLessThanOrEqual(Rooms.loosest, 0.70)
    }

    func testRequestNamesARoom() {
        let names = ["Bedroom", "Kitchen", "Living Room", "Guest Bedroom"]
        XCTAssertEqual(Rooms.named(in: "send me a pic in the kitchen", names: names), 1)
        XCTAssertEqual(Rooms.named(in: "selfie on the couch in the living room?", names: names), 2)
        XCTAssertEqual(Rooms.named(in: "full body in our livingroom", names: names), 2)
        XCTAssertEqual(Rooms.named(in: "a photo in the guest bedroom", names: names), 3)
        XCTAssertEqual(Rooms.named(in: "pic from the BEDROOM", names: names), 0)
        XCTAssertNil(Rooms.named(in: "send me a pic at the beach", names: names))
        XCTAssertNil(Rooms.named(in: "kitchenette", names: names))
    }

    func testPhotoChoiceIsStable() {
        XCTAssertNil(Rooms.photoIndex(count: 0, seed: 7))
        XCTAssertEqual(Rooms.photoIndex(count: 3, seed: 7), Rooms.photoIndex(count: 3, seed: 7))
        XCTAssertEqual(Rooms.photoIndex(count: 3, seed: 7), 1)
    }

    func testNamesAndPeople() {
        XCTAssertNil(Rooms.cleanName("   "))
        XCTAssertEqual(Rooms.cleanName("  Office \nmore"), "Office")
        XCTAssertEqual(Rooms.cleanName(String(repeating: "A", count: 60))?.count, 40)
        XCTAssertEqual(Rooms.peopleCount("PEOPLE: 0"), 0)
        XCTAssertEqual(Rooms.peopleCount("people: 2"), 2)
        XCTAssertEqual(Rooms.peopleCount("PEOPLE: none"), 0)
        XCTAssertNil(Rooms.peopleCount("It's a kitchen."))
        XCTAssertTrue(Rooms.setting("Kitchen").hasPrefix("in this kitchen"))
    }
}

final class CaptionImportTests: XCTestCase {
    func testStylesAndPositions() {
        XCTAssertEqual(CaptionOverlay.Style.allCases.count, 3)
        XCTAssertEqual(CaptionOverlay.Position.allCases, [.top, .middle, .bottom])
        XCTAssertEqual(CaptionOverlay.Position(rawValue: "bottom"), .bottom)
    }

    func testWriteOnPhotoInstructionCarriesWhatWasSeen() {
        let text = CaptionOverlay.writeOnPhotoInstruction(seen: "SEEN_A", hint: "HINT_A")
        XCTAssertTrue(text.contains("SEEN_A"))
        XCTAssertTrue(text.contains("HINT_A"))
        XCTAssertFalse(CaptionOverlay.writeOnPhotoInstruction(seen: "SEEN_A", hint: " ").contains("What he wants"))
    }
}

final class PrivateModelTests: XCTestCase {
    private func manifest(_ paths: [String], format: Int = 1, base: String = "sdxl") -> PrivateModelManifest {
        let files = paths.map { ["asset": $0.replacingOccurrences(of: "/", with: "."), "path": $0, "size": 1, "sha256": "00"] as [String: Any] }
        let json: [String: Any] = ["format": format, "name": "Test", "base": base, "imageSize": 1024, "files": files]
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(PrivateModelManifest.self, from: data)
    }
    private let complete = ["TextEncoder", "TextEncoder2", "UnetChunk1", "UnetChunk2", "VAEDecoder", "VAEEncoder"]
        .flatMap { ["\($0).mlpackage/Manifest.json", "\($0).mlpackage/Data/com.apple.CoreML/weights/weight.bin"] } + ["vocab.json", "merges.txt"]

    func testCompleteManifestHasNoProblems() {
        let m = manifest(complete)
        XCTAssertEqual(m.problems, [])
        XCTAssertEqual(m.packages.count, 6)
        XCTAssertEqual(m.totalBytes, Int64(complete.count))
    }

    func testManifestProblems() {
        XCTAssertFalse(manifest(complete.filter { !$0.hasPrefix("UnetChunk2") }).problems.isEmpty)
        XCTAssertFalse(manifest(complete + ["../escape"]).problems.isEmpty)
        XCTAssertFalse(manifest(complete, format: 2).problems.isEmpty)
        XCTAssertFalse(manifest(complete, base: "sd15").problems.isEmpty)
    }

    func testRepoNames() {
        XCTAssertTrue(PrivateModelManifest.isValidRepo("owner/models"))
        XCTAssertFalse(PrivateModelManifest.isValidRepo("owner"))
        XCTAssertFalse(PrivateModelManifest.isValidRepo("owner/../x"))
        XCTAssertFalse(PrivateModelManifest.isValidRepo("a/b/c"))
    }

    func testPrivateSpecIsXLWithReference() {
        let spec = ImageModelCatalog.spec(.privateModel)
        XCTAssertTrue(spec.isXL)
        XCTAssertTrue(spec.supportsReference)
        XCTAssertEqual(spec.imageSize, 1024)
    }
}

final class DetailFramingTests: XCTestCase {
    func testNamedPartMakesDetailShotWithContext() {
        let shot = ImagePrompt.shot(request: "send me a pic of your shoulders", scene: "")
        XCTAssertEqual(shot.framing, .detail)
        XCTAssertEqual(shot.part, "shoulders")
        guard case .ok(let prompt, let negative) = ImagePrompt.build(appearance: "LOOK_A", scene: "", request: "send me a pic of your shoulders") else {
            return XCTFail("refused")
        }
        XCTAssertTrue(prompt.hasPrefix(ImagePrompt.adultPrefix + ", close-up, shoulder focus"), prompt)
        XCTAssertTrue(prompt.contains("head out of frame"), prompt)
        XCTAssertTrue(negative.contains("headshot"))
        XCTAssertTrue(negative.contains("face focus"))
    }

    func testOwnWordsAndWideFramingWin() {
        XCTAssertEqual(ImagePrompt.shot(request: "pic of your PARTWORD", scene: "", extraParts: ["PARTWORD"]).part, "partword")
        XCTAssertEqual(ImagePrompt.framing(request: "full body pic showing your legs", scene: ""), .fullBody)
        XCTAssertEqual(ImagePrompt.framing(request: "a close-up of your hands", scene: ""), .detail)
        XCTAssertEqual(ImagePrompt.framing(request: "a close-up of your smile", scene: ""), .closeUp)
    }

    func testSceneCanNotForceAHeadshot() {
        XCTAssertEqual(ImagePrompt.framing(request: "send me a pic", scene: "portrait of her by the window"), .fullBody)
        guard case .ok(let prompt, _) = ImagePrompt.build(appearance: "long hair, portrait, green eyes", scene: "close-up portrait by the window, smiling",
                                                          request: "send me a pic") else { return XCTFail("refused") }
        XCTAssertFalse(prompt.lowercased().contains("portrait"), prompt)
        XCTAssertTrue(prompt.contains("long hair"))
        XCTAssertTrue(prompt.contains("full body"))
    }

    func testZoom() {
        XCTAssertEqual(ImagePrompt.zoomStep("closer"), 1)
        XCTAssertEqual(ImagePrompt.zoomStep("zoom out a bit"), -1)
        XCTAssertEqual(ImagePrompt.zoomStep("closer. zoom out"), -1)
        XCTAssertEqual(ImagePrompt.zoomStep("send me a pic"), 0)
        XCTAssertEqual(ImagePrompt.framing(request: "full body pic. closer", scene: ""), .waistUp)
        XCTAssertEqual(ImagePrompt.framing(request: "waist up. wider please", scene: ""), .fullBody)
        XCTAssertTrue(ImagePrompt.isZoomFollowUp("a little closer please"))
        XCTAssertTrue(ImagePrompt.isZoomFollowUp("zoom out"))
        XCTAssertFalse(ImagePrompt.isZoomFollowUp("come closer and tell me about your day"))
        XCTAssertFalse(ImagePrompt.isZoomFollowUp("hello"))
        XCTAssertNotEqual(DetailFraming.keywords(part: "hands", zoom: 1), DetailFraming.keywords(part: "hands"))
        XCTAssertNotEqual(DetailFraming.keywords(part: "hands", zoom: -1), DetailFraming.keywords(part: "hands"))
    }
}

final class PrivateModelReleaseTests: XCTestCase {
    func testOnlyCompletePhotoModelReleasesCountAsUpdates() {
        let model = ["manifest.json", "UnetChunk1.mlmodelc.zip", "TextEncoder.Manifest.json"]
        XCTAssertTrue(PrivateModelRelease.isPhotoModel(tag: "illustrated-v2", assetNames: model))
        // A training-set release marked latest: no manifest, no model parts.
        XCTAssertFalse(PrivateModelRelease.isPhotoModel(tag: "training-set", assetNames: ["faces.tar", "body.tar"]))
        // A LoRA release with a manifest but no Core ML model.
        XCTAssertFalse(PrivateModelRelease.isPhotoModel(tag: "lora", assetNames: ["manifest.json", "lora.safetensors"]))
        XCTAssertFalse(PrivateModelRelease.isPhotoModel(tag: "illustrated-v1", assetNames: model))
        XCTAssertFalse(PrivateModelRelease.isPhotoModel(tag: CharacterModel.tag, assetNames: model))
        XCTAssertFalse(PrivateModelRelease.isPhotoModel(tag: " ", assetNames: model))
        XCTAssertFalse(PrivateModelRelease.broken.contains(PrivateModelRelease.fallbackTag))
    }

    func testBrokenReleaseIsReplaced() {
        XCTAssertTrue(PrivateModelRelease.needsReplacing(installedTag: nil))
        XCTAssertTrue(PrivateModelRelease.needsReplacing(installedTag: ""))
        XCTAssertTrue(PrivateModelRelease.needsReplacing(installedTag: "illustrated-v1"))
        XCTAssertFalse(PrivateModelRelease.needsReplacing(installedTag: "illustrated-v2"))
    }
}

final class ChatGIFTests: XCTestCase {
    func testTypedAsks() {
        for ask in ["turn this into a gif", "Make it a GIF!", "can you gif it", "animate this photo", "make this move", "turn the photo into a gif please", "gif"] {
            XCTAssertTrue(ChatGIF.isAsk(ask), ask)
        }
        for other in ["what's your favorite gif site", "I love the giffords", "send me a photo", "how are you", "this is giving me life"] {
            XCTAssertFalse(ChatGIF.isAsk(other), other)
        }
    }

    func testFramePlan() {
        XCTAssertEqual(ChatGIF.seeds(base: 10), [10, 11, 12, 13, 14])
        XCTAssertEqual(ChatGIF.seeds(base: UInt32.max, count: 2), [UInt32.max, 0])
        XCTAssertTrue((0.3...0.4).contains(ChatGIF.strength))
        XCTAssertGreaterThanOrEqual(ChatGIF.frameCount, 3)
    }
}

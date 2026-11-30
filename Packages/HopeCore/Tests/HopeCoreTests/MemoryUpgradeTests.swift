import XCTest
@testable import HopeCore

/// Deterministic generator for the planner and surprise-photo tests.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

final class MemoryRankingTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testPinnedAlwaysSelectedAndOrderLowestFirst() {
        let pinned = MemoryItem(text: "pinned note", importance: 1, pinned: true, updatedAt: now.addingTimeInterval(-400 * 86_400))
        let strong = MemoryItem(text: "strong note", importance: 5, updatedAt: now)
        let weak = MemoryItem(text: "weak note", importance: 1, updatedAt: now.addingTimeInterval(-200 * 86_400))
        let picked = MemoryRanking.select([weak, pinned, strong], now: now, budgetTokens: 1000)
        XCTAssertEqual(picked.last?.id, pinned.id)
        XCTAssertEqual(picked.first?.id, weak.id)
    }

    func testBudgetDropsLowScoresButKeepsPinned() {
        let pinned = MemoryItem(text: String(repeating: "word ", count: 40), pinned: true, updatedAt: now)
        let other = MemoryItem(text: "another note", importance: 2, updatedAt: now)
        let picked = MemoryRanking.select([pinned, other], now: now, budgetTokens: 5)
        XCTAssertEqual(picked.map(\.id), [pinned.id])
    }

    func testOldMoodDropped() {
        let mood = MemoryItem(text: "tired", kind: .state, importance: 5, updatedAt: now.addingTimeInterval(-5 * 86_400))
        XCTAssertTrue(MemoryRanking.select([mood], now: now, budgetTokens: 100).isEmpty)
    }

    func testRecencyDecay() {
        let fresh = MemoryItem(text: "a", kind: .moment, importance: 4, updatedAt: now)
        let old = MemoryItem(text: "b", kind: .moment, importance: 4, updatedAt: now.addingTimeInterval(-90 * 86_400))
        XCTAssertEqual(MemoryRanking.score(old, now: now), MemoryRanking.score(fresh, now: now) / 2, accuracy: 0.0001)
    }

    func testUpdateReplacesInsteadOfDuplicating() {
        let known = MemoryItem(text: "works as a nurse at the city hospital", kind: .aboutHim)
        let same = MemoryItem(text: "Works as a nurse at the city hospital", kind: .aboutHim)
        XCTAssertEqual(MemoryRanking.update(for: same, in: [known]), .duplicate(known.id))
        let changed = MemoryItem(text: "works as a nurse at the county hospital", kind: .aboutHim)
        XCTAssertEqual(MemoryRanking.update(for: changed, in: [known]), .replace(known.id))
        let unrelated = MemoryItem(text: "has a dog called Max", kind: .aboutHim)
        XCTAssertEqual(MemoryRanking.update(for: unrelated, in: [known]), .add)
        XCTAssertEqual(MemoryRanking.update(for: unrelated, replacing: known.id, in: [known]), .replace(known.id))
    }

    func testPinnedNeverReplacedBySimilarity() {
        let pinned = MemoryItem(text: "works as a nurse at the city hospital", pinned: true)
        let changed = MemoryItem(text: "works as a nurse at the county hospital")
        XCTAssertEqual(MemoryRanking.update(for: changed, in: [pinned]), .add)
    }

    func testOnlyOneMood() {
        let mood = MemoryItem(text: "stressed about work", kind: .state)
        let new = MemoryItem(text: "happy today", kind: .state)
        XCTAssertEqual(MemoryRanking.update(for: new, in: [mood]), .replace(mood.id))
    }

    func testParse() {
        let reply = """
        - JOKE | 4 | the burnt toast thing | replaces -
        - NOW | 2 | tired after a long shift | replaces 3
        - plain note
        nonsense line
        - JOKE | 4 | the burnt toast thing | replaces -
        """
        let parsed = MemoryRanking.parse(reply, now: now)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].item.kind, .joke)
        XCTAssertEqual(parsed[0].item.importance, 4)
        XCTAssertNil(parsed[0].replaces)
        XCTAssertEqual(parsed[1].item.kind, .state)
        XCTAssertEqual(parsed[1].replaces, 3)
        XCTAssertEqual(parsed[2].item.kind, .aboutHim)
        XCTAssertEqual(parsed[2].item.text, "plain note")
    }

    func testKindTagsRoundTrip() {
        for kind in MemoryKind.allCases { XCTAssertEqual(MemoryKind.fromTag(kind.tag), kind) }
    }
}

final class RetrievalTests: XCTestCase {
    func testCosineAndTop() {
        XCTAssertEqual(Retrieval.cosine([1, 0], [1, 0]), 1, accuracy: 0.0001)
        XCTAssertEqual(Retrieval.cosine([1, 0], [0, 1]), 0, accuracy: 0.0001)
        let a = UUID(), b = UUID(), c = UUID()
        let top = Retrieval.top(2, for: [1, 0], in: [
            .init(id: a, vector: [0.9, 0.1]), .init(id: b, vector: [0, 1]), .init(id: c, vector: [1, 0]),
        ], threshold: 0.5)
        XCTAssertEqual(top.map(\.0), [c, a])
    }

    func testEncodeDecode() {
        let v: [Float] = [0.25, -1, 3.5]
        XCTAssertEqual(Retrieval.decode(Retrieval.encode(v)), v)
    }
}

final class TurnNoteTests: XCTestCase {
    func testBuildIncludesSectionsAndEndsWithHisMessage() {
        let note = TurnNote.build(time: "It's Monday evening.", plans: ["dinner Friday"], recalled: ["an earlier moment"], loved: ["a reply he loved"])
        XCTAssertTrue(note.hasPrefix("[Notes for you only"))
        XCTAssertTrue(note.contains("Coming up:\n- dinner Friday"))
        XCTAssertTrue(note.contains("- an earlier moment"))
        XCTAssertTrue(note.contains("- a reply he loved"))
        XCTAssertTrue(note.hasSuffix("[His message]\n"))
    }

    func testBudgetLimitsItems() {
        let long = Array(repeating: String(repeating: "word ", count: 50), count: 20)
        let note = TurnNote.build(time: "now", plans: [], recalled: long, loved: [], budgetTokens: 200)
        XCTAssertLessThan(PromptBuilder.estimateTokens(note), 260)
    }

    func testDescribe() {
        XCTAssertEqual(TurnNote.describe(30 * 60), "30 minutes")
        XCTAssertEqual(TurnNote.describe(3 * 3600), "3 hours")
        XCTAssertEqual(TurnNote.describe(3 * 86_400), "3 days")
    }
}

final class ConsistencyCheckTests: XCTestCase {
    func testVerdicts() {
        XCTAssertEqual(ConsistencyCheck.parse("OK", original: "hi"), .ok)
        if case .revised(let text) = ConsistencyCheck.parse("REVISED: new reply", original: "hi") {
            XCTAssertEqual(text, "new reply")
        } else {
            XCTFail("expected revised")
        }
        XCTAssertTrue(ConsistencyCheck.instruction(reply: "the reply").contains("the reply"))
    }
}

final class InitiativePlannerTests: XCTestCase {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    func testSlotsInsideWindowAndSpaced() {
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 0))!
        var settings = InitiativeSettings()
        settings.textsMin = 4
        settings.textsMax = 4
        settings.photosMin = 1
        settings.photosMax = 1
        var rng = SeededGenerator(state: 7)
        let slots = InitiativePlanner.plan(day: day, now: day, settings: settings, taken: [], lastFromHim: nil, calendar: calendar, random: &rng)
        XCTAssertEqual(slots.count, 5)
        XCTAssertEqual(slots.filter { $0.kind == .photo }.count, 1)
        for slot in slots {
            let hour = calendar.component(.hour, from: slot.date)
            XCTAssertTrue((8..<22).contains(hour))
        }
        for (a, b) in zip(slots, slots.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b.date.timeIntervalSince(a.date), InitiativePlanner.minimumGap)
        }
    }

    func testDisabledPlansNothing() {
        var settings = InitiativeSettings()
        settings.enabled = false
        var rng = SeededGenerator(state: 1)
        XCTAssertTrue(InitiativePlanner.plan(day: Date(), now: Date(), settings: settings, taken: [], lastFromHim: nil, random: &rng).isEmpty)
    }

    func testPastWindowPlansNothing() {
        let late = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 23))!
        var rng = SeededGenerator(state: 3)
        XCTAssertTrue(InitiativePlanner.plan(day: late, now: late, settings: InitiativeSettings(), taken: [], lastFromHim: nil,
                                             calendar: calendar, random: &rng).isEmpty)
    }

    func testInstructionsMentionTimeAndGap() {
        let text = InitiativePlanner.textInstruction(deliverAt: "Tuesday 9:00 AM", gap: "2 days", userName: "Sam")
        XCTAssertTrue(text.contains("Tuesday 9:00 AM"))
        XCTAssertTrue(text.contains("2 days"))
        XCTAssertTrue(text.contains("Sam"))
    }
}

final class HeartAndSurpriseTests: XCTestCase {
    func recipe(_ scene: String, _ request: String, seed: UInt32 = 1) -> PhotoRecipe {
        PhotoRecipe(prompt: "a, b", negative: "", scene: scene, request: request, framing: "Full body", seed: seed,
                    model: "m", steps: 20, guidance: 6, size: 1024, roomID: nil)
    }

    func testFavoredNeedsTwoHeartsAndSkipsPresent() {
        let favored = HeartBias.favored(hearted: ["red dress, beach", "red dress, garden", "blue hat"], excluding: "garden")
        XCTAssertEqual(favored, ["red dress"])
        XCTAssertTrue(HeartBias.favored(hearted: ["red dress, beach", "red dress"], excluding: "red dress").isEmpty)
    }

    func testDisfavoredSkipsLovedAndFraming() {
        let avoid = HeartBias.disfavored(rejected: ["green coat, full body shot", "green coat, full body shot", "yellow"],
                                          hearted: [], current: "beach")
        XCTAssertEqual(avoid, ["green coat"])
        XCTAssertTrue(HeartBias.disfavored(rejected: ["green coat", "green coat"], hearted: ["green coat"], current: "").isEmpty)
    }

    func testSurprisePrefersHeartedAndUsesNewSeed() {
        let hearted = [recipe("on the beach", "sun hat", seed: 5)]
        var heartedPicks = 0
        var rng = SeededGenerator(state: 11)
        for _ in 0..<100 {
            let choice = SurprisePhoto.pick(hearted: hearted, recent: [(scene: "kitchen", request: "apron")], styleWords: "", random: &rng)
            if choice.request == "sun hat" { heartedPicks += 1 }
            XCTAssertNotEqual(choice.seed, 0)
        }
        XCTAssertGreaterThan(heartedPicks, 60)
    }

    func testSurpriseFallsBackAndAppendsStyleWords() {
        var rng = SeededGenerator(state: 2)
        let recent = SurprisePhoto.pick(hearted: [], recent: [(scene: "kitchen", request: "apron")], styleWords: "style words", random: &rng)
        XCTAssertEqual(recent.scene, "kitchen")
        XCTAssertEqual(recent.request, "apron, style words")
        let none = SurprisePhoto.pick(hearted: [], recent: [], styleWords: "", random: &rng)
        XCTAssertFalse(none.scene.isEmpty)
    }

    func testRecipeCodable() throws {
        let r = recipe("s", "r", seed: 42)
        XCTAssertEqual(try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(r)), r)
    }

    func testBuildUsesFavoredAndAvoid() {
        guard case .ok(let prompt, let negative) = ImagePrompt.build(appearance: "", scene: "on the beach", favored: ["red dress"], avoid: ["green coat"]) else {
            return XCTFail("expected ok")
        }
        XCTAssertTrue(prompt.contains("red dress"))
        XCTAssertTrue(negative.contains("green coat"))
        XCTAssertTrue(negative.contains("teen"))
    }
}

final class StyleAndReferenceTests: XCTestCase {
    func testStyles() {
        guard case .ok(let painterly, _) = ImagePrompt.build(appearance: "", scene: "park"),
              case .ok(let realistic, _) = ImagePrompt.build(appearance: "", scene: "park", style: .realistic) else {
            return XCTFail("expected ok")
        }
        XCTAssertTrue(painterly.contains(ImagePrompt.painterlyStyle))
        XCTAssertTrue(realistic.contains(ImagePrompt.photoStyle))
        XCTAssertTrue(painterly.hasPrefix(ImagePrompt.adultPrefix))
        XCTAssertTrue(realistic.hasPrefix(ImagePrompt.adultPrefix))
    }

    func testPrivateRefOnlyWhenCalledFor() {
        let refs = [PrivateRef(fileName: "a", tag: "hands"), PrivateRef(fileName: "b", tag: "face")]
        XCTAssertEqual(PrivateRef.pick(refs, request: "show me your hands", framing: .detail, seed: 1)?.fileName, "a")
        XCTAssertEqual(PrivateRef.pick(refs, request: "a close-up of your face", framing: .closeUp, seed: 1)?.fileName, "b")
        XCTAssertNil(PrivateRef.pick(refs, request: "you at the beach", framing: .fullBody, seed: 1))
        XCTAssertNil(PrivateRef.pick(refs, request: "your feet", framing: .detail, seed: 1))
        XCTAssertEqual(PrivateRef.pick([PrivateRef(fileName: "c", tag: "hand")], request: "your hands", framing: .detail, seed: 1)?.fileName, "c")
    }
}

final class CoreSheetTests: XCTestCase {
    func testCoreSheetAndVoiceInPrompt() {
        var builder = PromptBuilder(userName: "Sam", contextTokens: 4096)
        builder.coreSheet = "core identity text"
        builder.voiceExamples = ["example line one", "example line two"]
        let prompt = builder.build(profile: PersonaProfile(), facts: [], summary: "", turns: [])
        let system = prompt.first?.content ?? ""
        XCTAssertTrue(system.contains("core identity text"))
        XCTAssertTrue(system.contains("example line one"))
    }
}

final class StyleTagsAndImportTests: XCTestCase {
    func testTagsParsed() {
        let tags = StyleTags.parse("AGES: 30\nTAGS: Soft light, full body, beach, soft light, red dress.")
        XCTAssertEqual(tags, "soft light, full body, beach, red dress")
    }

    func testTagsRefusedForMinorOrMissing() {
        XCTAssertNil(StyleTags.parse("AGES: 15\nTAGS: beach"))
        XCTAssertNil(StyleTags.parse("AGES: 30"))
    }

    func testImageKinds() {
        XCTAssertEqual(ImageImport.kind(Data("GIF89a".utf8) + Data(repeating: 0, count: 10)), .gif)
        XCTAssertEqual(ImageImport.kind(Data([0x89, 0x50, 0x4E, 0x47]) + Data(repeating: 0, count: 10)), .png)
        XCTAssertEqual(ImageImport.kind(Data([0xFF, 0xD8, 0xFF]) + Data(repeating: 0, count: 10)), .jpeg)
        XCTAssertNil(ImageImport.kind(Data("<html><body>".utf8) + Data(repeating: 0, count: 10)))
    }

    func testLinks() {
        XCTAssertEqual(ImageImport.link(" http://example.com/a.gif ")?.absoluteString, "https://example.com/a.gif")
        XCTAssertNil(ImageImport.link("ftp://example.com/a.gif"))
        XCTAssertNil(ImageImport.link("https://user:pw@example.com/a.gif"))
        XCTAssertNil(ImageImport.link("not a link"))
    }
}

final class OnePromptComicTests: XCTestCase {
    func testOutlineParsed() {
        let text = """
        TITLE: Night Market
        CHARACTER: Mara | adult woman, short silver hair, green eyes, leather jacket
        PAGE 1 | PANELS: 3 | SUMMARY: They meet at the market.
        PAGE 2 | PANELS: 9 | SUMMARY: A chase.
        """
        let outline = Comics.parseOutline(text, pageCount: 3)
        XCTAssertEqual(outline.title, "Night Market")
        XCTAssertEqual(outline.cast.map(\.name), ["Mara"])
        XCTAssertEqual(outline.pages.count, 3)
        XCTAssertEqual(outline.pages[0].panels, 3)
        XCTAssertEqual(outline.pages[1].panels, 6)
        XCTAssertEqual(outline.pages[2].panels, 4)
        XCTAssertEqual(Comics.layout(panels: 3), .three)
    }

    func testPanelSeedUsesCharacterOnlyWithoutHer() {
        let mara = Comics.Character(name: "Mara", look: "silver hair", seed: 77)
        let alone = Comics.Panel(scene: "Mara at the stall")
        XCTAssertEqual(Comics.panelSeed(alone, others: [mara], herName: "Hope"), 77)
        let together = Comics.Panel(scene: "Hope and Mara laugh")
        XCTAssertNil(Comics.panelSeed(together, others: [mara], herName: "Hope"))
        XCTAssertNil(Comics.panelSeed(Comics.Panel(scene: "Hope alone"), others: [mara], herName: "Hope"))
    }

    func testSpeakerOnlyCharacterAddedToScene() {
        let mara = Comics.Character(name: "Mara", look: "silver hair")
        let scene = Comics.panelScene(Comics.Panel(scene: "a busy street", speaker: "Mara"), others: [mara])
        XCTAssertTrue(scene.contains("silver hair"))
    }

    func testLockedLook() {
        let spec = Comics.Look.spec(from: ImageModelCatalog.spec(.wai17))
        XCTAssertEqual(spec.stepCount, Comics.Look.stepCount)
        XCTAssertEqual(spec.guidanceScale, Comics.Look.guidance)
        guard case .ok(let prompt, _) = ImagePrompt.build(appearance: "", scene: "a street", illustrated: true, styleOverride: Comics.Look.styleTags) else {
            return XCTFail("expected ok")
        }
        XCTAssertTrue(prompt.hasPrefix(ImagePrompt.adultPrefix))
        XCTAssertEqual(Comics.pageAspect, 0.707, accuracy: 0.001)
    }
}

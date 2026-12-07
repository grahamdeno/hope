import XCTest
@testable import HopeCore

/// Build 14: photo-request classifier, image shapes and shape packs, hosted chat models, speculative
/// decoding's accept rule and the trimmed context. Placeholder text only.
final class PhotoRequestClassifierTests: XCTestCase {
    func testFastPathYesForKeywordRequests() {
        for text in ["send me a pic", "can I see a photo?", "selfie?", "show me your outfit"] {
            XCTAssertEqual(PhotoRequestClassifier.fastPath(text), .yes, text)
        }
    }

    func testFastPathNoForNegationsAndEmpty() {
        for text in ["don't send a photo", "no more pics", "stop sending selfies", "👍", "...", "  "] {
            XCTAssertEqual(PhotoRequestClassifier.fastPath(text), .no, text)
        }
    }

    func testFastPathAsksTheModelWhenKeywordsDontSettleIt() {
        for text in ["I'd love a glimpse of you right now", "how was your day", "yes please", "what do you look like at the moment"] {
            XCTAssertEqual(PhotoRequestClassifier.fastPath(text), .ask, text)
        }
    }

    func testProbabilityFromLogits() throws {
        let p = try XCTUnwrap(PhotoRequestClassifier.probability(yesLogits: [5, 1], noLogits: [1]))
        XCTAssertGreaterThan(p, 0.95)
        let q = try XCTUnwrap(PhotoRequestClassifier.probability(yesLogits: [0], noLogits: [0]))
        XCTAssertEqual(q, 0.5, accuracy: 1e-9)
        let r = try XCTUnwrap(PhotoRequestClassifier.probability(yesLogits: [-3, .nan], noLogits: [2, 1]))
        XCTAssertLessThan(r, 0.05)
        XCTAssertNil(PhotoRequestClassifier.probability(yesLogits: [], noLogits: [1]))
        XCTAssertNil(PhotoRequestClassifier.probability(yesLogits: [.nan], noLogits: [1]))
    }

    func testDecide() {
        XCTAssertTrue(PhotoRequestClassifier.decide(.yes, probability: nil))
        XCTAssertFalse(PhotoRequestClassifier.decide(.no, probability: 0.99))
        XCTAssertTrue(PhotoRequestClassifier.decide(.ask, probability: 0.8))
        XCTAssertFalse(PhotoRequestClassifier.decide(.ask, probability: 0.4))
        XCTAssertFalse(PhotoRequestClassifier.decide(.ask, probability: nil), "no answer from the model is a no")
    }

    func testPromptIsTwoMessagesAndClipsLongText() {
        let long = String(repeating: "FACT_A ", count: 200)
        let prompt = PhotoRequestClassifier.prompt(message: long, herPrevious: "NAME_A")
        XCTAssertEqual(prompt.map(\.role), [.system, .user])
        XCTAssertTrue(prompt[1].content.contains("NAME_A"))
        XCTAssertLessThan(prompt[1].content.count, PhotoRequestClassifier.maxCharacters + 400)
        XCTAssertFalse(PhotoRequestClassifier.prompt(message: "hi", herPrevious: nil)[1].content.contains("previous"))
    }
}

final class ImageShapeTests: XCTestCase {
    func testSizesAreMultiplesOf64() {
        for shape in ImageShape.allCases {
            for xl in [true, false] {
                let s = shape.size(xl: xl)
                XCTAssertEqual(s.width % 64, 0)
                XCTAssertEqual(s.height % 64, 0)
            }
        }
        XCTAssertTrue(ImageShape.portrait.size(xl: true) == (832, 1216))
        XCTAssertTrue(ImageShape.landscape.size(xl: true) == (1216, 832))
        XCTAssertTrue(ImageShape.portrait.size(xl: false) == (512, 768))
    }

    func testClosest() {
        XCTAssertEqual(ImageShape.closest(toAspect: 0.7), .portrait)
        XCTAssertEqual(ImageShape.closest(toAspect: 1.5), .landscape)
        XCTAssertEqual(ImageShape.closest(toAspect: 1.05), .square)
        XCTAssertEqual(ImageShape.closest(toAspect: 0.7, among: [.square]), .square)
        XCTAssertEqual(ImageShape.closest(toAspect: .nan), .square)
    }

    func testAskedAndAutomatic() {
        XCTAssertEqual(ImageShape.asked(in: "a landscape one"), .landscape)
        XCTAssertEqual(ImageShape.asked(in: "make it vertical"), .portrait)
        XCTAssertNil(ImageShape.asked(in: "a photo"))
        XCTAssertEqual(ImageShape.automatic(request: nil, scene: "standing in a kitchen", framing: .fullBody), .portrait)
        XCTAssertEqual(ImageShape.automatic(request: nil, scene: "smiling", framing: .closeUp), .square)
        // Her photo-real character model draws close-ups tall, like the pod pictures he picked.
        XCTAssertEqual(ImageShape.automatic(request: nil, scene: "smiling", framing: .closeUp, photoReal: true), .portrait)
        XCTAssertEqual(ImageShape.automatic(request: nil, scene: "lying on the couch", framing: .waistUp), .landscape)
        XCTAssertEqual(ImageShape.automatic(request: "wide shot please", scene: "x", framing: .closeUp), .landscape)
    }

    func testComicPanelShapes() {
        let all = ImageShape.allCases
        let frames = Comics.Layout.two.frames()
        // Two full-width rows on a tall page: each is wide.
        XCTAssertEqual(Comics.shape(for: frames[0], available: all), .landscape)
        // A splash panel is page-shaped: tall.
        XCTAssertEqual(Comics.shape(for: Comics.Layout.splash.frames()[0], available: all), .portrait)
        XCTAssertEqual(Comics.coverShape(available: all), .portrait)
        XCTAssertEqual(Comics.coverShape(available: []), .square)
    }

    private func file(_ path: String, _ asset: String) -> PrivateModelManifest.File {
        PrivateModelManifest.File(asset: asset, path: path, size: 10, sha256: String(repeating: "a", count: 64))
    }

    func testShapePackChecks() {
        let good = ShapePack(kind: "private", shape: .portrait, width: 832, height: 1216, files: [
            file("UnetChunk1.mlpackage/Manifest.json", "a"), file("UnetChunk2.mlpackage/Manifest.json", "b"),
            file("VAEDecoder.mlpackage/Manifest.json", "c"), file("VAEEncoder.mlpackage/Manifest.json", "d"),
        ])
        XCTAssertEqual(good.problems, [])
        XCTAssertEqual(good.totalBytes, 40)
        let noUnet = ShapePack(kind: "private", shape: .portrait, width: 832, height: 1216, files: [file("VAEDecoder.mlpackage/x", "c")])
        XCTAssertTrue(noUnet.problems.contains("missing Unet"))
        let sneaky = ShapePack(kind: "private", shape: .landscape, width: 1216, height: 832, files: [
            file("Unet.mlpackage/x", "a"), file("VAEDecoder.mlpackage/x", "b"), file("TextEncoder.mlpackage/x", "c"), file("../x", "d"),
        ])
        XCTAssertTrue(sneaky.problems.contains { $0.hasPrefix("unexpected part") })
        XCTAssertTrue(sneaky.problems.contains { $0.hasPrefix("bad path") })
        let square = ShapePack(kind: "private", shape: .square, width: 1024, height: 1024, files: good.files)
        XCTAssertFalse(square.problems.isEmpty)
        let manifest = ShapePackManifest(packs: [good, noUnet])
        XCTAssertEqual(manifest.pack(.privateModel, .portrait), good)
        XCTAssertEqual(manifest.packs(for: .privateModel).count, 1, "packs with problems are skipped")
        XCTAssertNil(manifest.pack(.privateModel, .landscape))
        XCTAssertTrue(ShapePack.isReplaced("UnetChunk2.mlmodelc"))
        XCTAssertTrue(ShapePack.isReplaced("VAEEncoder.mlmodelc"))
        XCTAssertFalse(ShapePack.isReplaced("TextEncoder2.mlmodelc"))
        XCTAssertFalse(ShapePack.isReplaced("vocab.json"))
    }

    func testShapePackManifestDecodes() throws {
        let json = """
        {"format":1,"packs":[{"kind":"wai17","shape":"landscape","width":1216,"height":832,"files":[
        {"asset":"a","path":"Unet.mlpackage/Manifest.json","size":1,"sha256":"x"},
        {"asset":"b","path":"VAEDecoder.mlpackage/Manifest.json","size":2,"sha256":"y"}]}]}
        """
        let manifest = try JSONDecoder().decode(ShapePackManifest.self, from: Data(json.utf8))
        XCTAssertEqual(manifest.problems, [])
        XCTAssertEqual(manifest.pack(.wai17, .landscape)?.totalBytes, 3)
    }
}

final class HostedModelTests: XCTestCase {
    func testPartsAddUpAndFitGitHubsLimit() {
        for model in HostedCatalog.all {
            XCTAssertTrue(model.partsAddUp, model.id)
            XCTAssertEqual(model.sha256.count, 64)
            for part in model.parts {
                XCTAssertLessThan(part.size, 2_147_483_648, part.asset)
                XCTAssertEqual(part.sha256.count, 64)
            }
        }
        XCTAssertEqual(Set(HostedCatalog.all.flatMap(\.parts).map(\.asset)).count, HostedCatalog.all.flatMap(\.parts).count)
    }

    func testChoices() {
        XCTAssertNil(ChatModelChoice.lexi.hosted)
        XCTAssertEqual(ChatModelChoice.lexi.fileName, ModelCatalog.standard.fileName)
        XCTAssertEqual(ChatModelChoice.stheno.hosted, HostedCatalog.stheno)
        XCTAssertEqual(ChatModelChoice.wren.hosted, HostedCatalog.wren)
        XCTAssertEqual(ChatModelChoice.lunaris.hosted, HostedCatalog.lunaris)
        XCTAssertEqual(ChatModelChoice.wren2.hosted, HostedCatalog.wren2)
        XCTAssertEqual(ChatModelChoice.offered(physicalMemory: 8_000_000_000).count, 6)
        XCTAssertEqual(ChatModelChoice.offered(physicalMemory: 6_000_000_000), [])
        XCTAssertEqual(Set(ChatModelChoice.allCases.map(\.fileName)).count, 6)
    }

    func testWrenIsTheMergedPass3Model() {
        let wren = HostedCatalog.wren
        XCTAssertEqual(wren.id, "wren-lunaris-1")
        XCTAssertEqual(wren.size, 4_447_662_912)
        XCTAssertEqual(wren.sha256, "e0cd0a19fbb7e799fad695bec1be25c1f6eac6506fe162ef55f67b893202a169")
        XCTAssertEqual(wren.parts.count, 3)
        XCTAssertTrue(wren.partsAddUp)
        XCTAssertEqual(HostedCatalog.all.first, wren)
        XCTAssertTrue(HostedCatalog.all.contains(HostedCatalog.lunaris))
        XCTAssertNotEqual(wren.fileName, HostedCatalog.lunaris.fileName)
    }

    func testWren2ComesFromItsOwnReleaseAndTheOthersFromChatV1() {
        let wren2 = HostedCatalog.wren2
        XCTAssertEqual(wren2.releaseTag, "wren2-chat-2026-12-05")
        XCTAssertEqual(wren2.size, 4_447_662_880)
        XCTAssertEqual(wren2.parts.count, 3)
        XCTAssertTrue(wren2.partsAddUp)
        XCTAssertNotEqual(wren2.fileName, HostedCatalog.wren.fileName)
        XCTAssertTrue(HostedCatalog.all.contains(wren2))
        XCTAssertEqual(ChatModelChoice.wren22.hosted, HostedCatalog.wren22)
        let wren22 = HostedCatalog.wren22
        XCTAssertEqual(wren22.releaseTag, "wren22c-chat-2026-12-06")
        XCTAssertEqual(wren22.size, 4_447_662_880)
        XCTAssertEqual(wren22.parts.count, 3)
        XCTAssertTrue(wren22.partsAddUp)
        XCTAssertEqual(Set([HostedCatalog.wren, wren2, wren22].map(\.fileName)).count, 3)
        XCTAssertTrue(HostedCatalog.all.contains(wren22))
        for model in [HostedCatalog.wren, HostedCatalog.lunaris, HostedCatalog.stheno, HostedCatalog.draft] {
            XCTAssertEqual(model.releaseTag, PrivateReleases.chatTag, model.id)
        }
    }
}

final class SpeculativeTests: XCTestCase {
    func testAcceptsMatchingPrefixThenTheCorrection() {
        let result = Speculative.verify(drafted: [1, 2, 3, 4]) { [1, 2, 9, 4, 5][$0] }
        XCTAssertEqual(result.tokens, [1, 2, 9])
        XCTAssertEqual(result.accepted, 2)
    }

    func testAllAcceptedAddsABonusToken() {
        let result = Speculative.verify(drafted: [1, 2]) { [1, 2, 7][$0] }
        XCTAssertEqual(result.tokens, [1, 2, 7])
        XCTAssertEqual(result.accepted, 2)
    }

    func testNoneAccepted() {
        var calls = 0
        let result = Speculative.verify(drafted: [1, 2, 3]) { _ in calls += 1; return 8 }
        XCTAssertEqual(result.tokens, [8])
        XCTAssertEqual(result.accepted, 0)
        XCTAssertEqual(calls, 1, "stops sampling at the first disagreement")
    }

    func testEndOfReplyStops() {
        let result = Speculative.verify(drafted: [1, 2, 3]) { $0 < 1 ? 1 : nil }
        XCTAssertEqual(result.tokens, [1])
        XCTAssertEqual(result.accepted, 1)
    }

    func testEmptyDraftIsPlainDecoding() {
        let result = Speculative.verify(drafted: [Int]()) { _ in 5 }
        XCTAssertEqual(result.tokens, [5])
        XCTAssertEqual(result.accepted, 0)
    }

    func testDraftOnlyWhenItFits() {
        XCTAssertTrue(Speculative.canUseDraft(availableMemory: 7_000_000_000, modelBytes: 4_447_667_488, draftBytes: 773_025_920))
        XCTAssertFalse(Speculative.canUseDraft(availableMemory: 6_200_000_000, modelBytes: 4_447_667_488, draftBytes: 773_025_920))
        XCTAssertFalse(Speculative.canUseDraft(availableMemory: 0, modelBytes: 1, draftBytes: 1))
    }
}

final class ContextTrimTests: XCTestCase {
    private func turns(_ n: Int) -> [PromptMessage] {
        (0..<n).map { PromptMessage(role: $0 % 2 == 0 ? .user : .assistant, content: "FACT_A \($0) " + String(repeating: "word ", count: 40)) }
    }

    func testCapAppliesOnlyWithASummary() {
        var builder = PromptBuilder(contextTokens: 8192)
        builder.turnTokenCap = ContextTrim.turnTokensWithSummary
        let profile = PersonaProfile()
        let many = turns(200)
        let withSummary = builder.build(profile: profile, facts: [], summary: "FACT_A happened.", turns: many)
        let without = builder.build(profile: profile, facts: [], summary: "", turns: many)
        XCTAssertLessThan(withSummary.count, without.count)
        let kept = withSummary.dropFirst().reduce(0) { $0 + PromptBuilder.estimateTokens($1.content) }
        XCTAssertLessThanOrEqual(kept, ContextTrim.turnTokensWithSummary)
        XCTAssertEqual(withSummary.last, many.last, "his newest message is always kept")
        XCTAssertNotEqual(withSummary[1].role, .assistant)
    }

    func testNoCapByDefault() {
        let builder = PromptBuilder(contextTokens: 8192)
        let a = builder.build(profile: PersonaProfile(), facts: [], summary: "FACT_A", turns: turns(200))
        var capped = builder
        capped.turnTokenCap = nil
        XCTAssertEqual(a, capped.build(profile: PersonaProfile(), facts: [], summary: "FACT_A", turns: turns(200)))
    }

    func testTrimmedNumbers() {
        XCTAssertLessThan(ContextTrim.memoryBudget, 700)
        XCTAssertLessThan(ContextTrim.recalledMoments, 4)
        XCTAssertLessThan(ContextTrim.lovedReplies, 2)
    }
}

final class PoseIntentTests: XCTestCase {
    func testFastPath() {
        XCTAssertEqual(PoseIntent.fastPath("*leans back against the counter* hey you"), .yes)
        XCTAssertEqual(PoseIntent.fastPath("I'm curled up on the couch with tea"), .yes)
        XCTAssertEqual(PoseIntent.fastPath("I am sitting by the window"), .yes)
        XCTAssertEqual(PoseIntent.fastPath("How was work today?"), .no)
        XCTAssertEqual(PoseIntent.fastPath("are you sitting down for this?"), .ask)
    }

    func testDecideAndRateLimit() {
        XCTAssertTrue(PoseIntent.decide(.yes, probability: nil))
        XCTAssertFalse(PoseIntent.decide(.ask, probability: 0.5))
        XCTAssertTrue(PoseIntent.decide(.ask, probability: 0.9))
        XCTAssertTrue(PoseIntent.allowed(herRecentHadPhoto: [true, false, false, false, false]))
        XCTAssertFalse(PoseIntent.allowed(herRecentHadPhoto: [false, false, true]))
        XCTAssertEqual(PoseIntent.prompt(reply: "NAME_A").count, 2)
    }
}

final class MoodTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testDecaysTowardBaseline() {
        let high = MoodState(warmth: 1, energy: 1, missing: 0, updatedAt: t0)
        let later = Mood.decayed(high, to: t0.addingTimeInterval(Mood.halfLifeHours * 3600))
        XCTAssertEqual(later.warmth, Mood.baselineWarmth + (1 - Mood.baselineWarmth) / 2, accuracy: 1e-9)
        let muchLater = Mood.decayed(high, to: t0.addingTimeInterval(30 * 24 * 3600))
        XCTAssertEqual(muchLater.warmth, Mood.baselineWarmth, accuracy: 0.01)
        XCTAssertGreaterThan(muchLater.missing, 0.99)
        XCTAssertEqual(Mood.decayed(high, to: t0), high)
    }

    func testShiftsWithWhatHeSays() {
        let start = MoodState(updatedAt: t0)
        let warmer = Mood.update(start, message: "love you, thank you", now: t0)
        XCTAssertGreaterThan(warmer.warmth, start.warmth)
        let cooler = Mood.update(start, message: "whatever, leave me alone", now: t0)
        XCTAssertLessThan(cooler.warmth, start.warmth)
        let tired = Mood.update(start, message: "long day, so tired", now: t0)
        XCTAssertLessThan(tired.energy, start.energy)
        XCTAssertEqual(Mood.update(start, message: "hi", now: t0.addingTimeInterval(3 * 86400)).missing, 0, "his message resets missing him")
    }

    func testCarriesAcrossDaysAndStaysBounded() {
        var mood = MoodState(updatedAt: t0)
        for i in 0..<50 { mood = Mood.update(mood, message: "love you", now: t0.addingTimeInterval(Double(i) * 60)) }
        XCTAssertLessThanOrEqual(mood.warmth, 1)
        let nextDay = Mood.decayed(mood, to: mood.updatedAt.addingTimeInterval(86400))
        XCTAssertGreaterThan(nextDay.warmth, Mood.baselineWarmth + 0.1, "a good day still shows the next day")
        XCTAssertTrue(Mood.noteLine(nextDay, now: nextDay.updatedAt).contains("very affectionate") || Mood.noteLine(nextDay, now: nextDay.updatedAt).contains("warm"))
        XCTAssertTrue(Mood.words(MoodState(warmth: 0.4, energy: 0, missing: 0.9, updatedAt: t0)).contains("missed him"))
    }

    func testCodable() throws {
        let mood = MoodState(warmth: 0.1, energy: -0.2, missing: 0.3, updatedAt: t0)
        XCTAssertEqual(try JSONDecoder().decode(MoodState.self, from: JSONEncoder().encode(mood)), mood)
    }
}

final class DatedMemoryTests: XCTestCase {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()
    // Monday, Nov 30, 2026, noon New York.
    var now: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12))! }
    func day(_ y: Int, _ m: Int, _ d: Int) -> Date { calendar.date(from: DateComponents(year: y, month: m, day: d))! }

    func testFindsDays() {
        XCTAssertEqual(DateMention.find(in: "I have FACT_A tomorrow", now: now, calendar: calendar).map(\.date), [day(2026, 12, 1)])
        XCTAssertEqual(DateMention.find(in: "dinner on Friday?", now: now, calendar: calendar).first?.date, day(2026, 12, 4))
        XCTAssertEqual(DateMention.find(in: "dinner on Friday?", now: now, calendar: calendar).first?.kind, .plan)
        XCTAssertEqual(DateMention.find(in: "see you monday", now: now, calendar: calendar).first?.date, day(2026, 12, 7), "today's weekday means next week")
        let anniversary = DateMention.find(in: "our anniversary is March 3rd", now: now, calendar: calendar)
        XCTAssertEqual(anniversary.first?.kind, .anniversary)
        XCTAssertEqual(anniversary.first?.date, day(2026, 3, 3))
        XCTAssertEqual(DateMention.find(in: "FACT_A on 12/24", now: now, calendar: calendar).first?.date, day(2026, 12, 24))
        XCTAssertEqual(DateMention.find(in: "back on the 5th of January", now: now, calendar: calendar).first?.date, day(2027, 1, 5))
        XCTAssertEqual(DateMention.find(in: "my birthday is 2 feb", now: now, calendar: calendar).first?.kind, .birthday)
        XCTAssertTrue(DateMention.find(in: "how are you", now: now, calendar: calendar).isEmpty)
        XCTAssertTrue(DateMention.find(in: "it's 3/4 done", now: now, calendar: calendar).count <= 1)
    }

    func testOccurrenceAndDue() {
        let anniversary = DatedItem(text: "FACT_A", date: day(2024, 11, 30), kind: .anniversary)
        let tomorrow = DatedItem(text: "FACT_B", date: day(2026, 12, 1), kind: .plan)
        let past = DatedItem(text: "FACT_C", date: day(2026, 11, 2), kind: .plan)
        let later = DatedItem(text: "FACT_D", date: day(2026, 12, 20), kind: .mention)
        XCTAssertEqual(DatedMemories.daysUntil(anniversary, from: now, calendar: calendar), 0)
        XCTAssertNil(DatedMemories.occurrence(past, from: now, calendar: calendar))
        let due = DatedMemories.due([later, past, tomorrow, anniversary], now: now, calendar: calendar)
        XCTAssertEqual(due.map(\.text), ["FACT_A", "FACT_B"])
        var raised = anniversary
        raised.lastRaisedAt = now.addingTimeInterval(-3600)
        XCTAssertTrue(DatedMemories.due([raised], now: now, calendar: calendar).isEmpty, "not raised twice in a day")
        raised.lastRaisedAt = now.addingTimeInterval(-25 * 3600)
        XCTAssertEqual(DatedMemories.due([raised], now: now, calendar: calendar).count, 1)
        XCTAssertTrue(DatedMemories.line(anniversary, now: now, calendar: calendar).hasPrefix("Today (your anniversary)"))
        XCTAssertTrue(DatedMemories.line(tomorrow, now: now, calendar: calendar).hasPrefix("Tomorrow"))
        XCTAssertTrue(DatedMemories.line(later, now: now, calendar: calendar).hasPrefix("On Sun, Dec 20"))
    }

    func testRelevantAndNoteLines() {
        let trip = DatedItem(text: "He said: \"the beach trip with NAME_A\"", date: day(2026, 12, 20), kind: .plan)
        let other = DatedItem(text: "FACT_Z", date: day(2026, 12, 21), kind: .mention)
        XCTAssertEqual(DatedMemories.relevant([trip, other], to: "excited for the beach trip", now: now, calendar: calendar).map(\.id), [trip.id])
        let (lines, raised) = DatedMemories.noteLines([trip, other], message: "excited for the beach trip", now: now, calendar: calendar)
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(raised.isEmpty, "only due items count as raised")
        XCTAssertEqual(DatedMemories.text(for: "Hi. Dinner on Friday at 7! ok", phrase: "on friday"), "He said: \"Dinner on Friday at 7\"")
    }
}

#if canImport(CryptoKit) && canImport(CommonCrypto)
final class BackupArchiveTests: XCTestCase {
    func makeTree() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "bak-src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "Images"), withIntermediateDirectories: true)
        try Data("store FACT_A".utf8).write(to: root.appending(path: "Hope.store"))
        try Data().write(to: root.appending(path: "Hope.store-wal"))
        var big = [UInt8](repeating: 0, count: BackupArchive.chunkSize * 2 + 12345)
        for i in big.indices { big[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
        try Data(big).write(to: root.appending(path: "Images/a.png"))
        return root
    }

    func files(_ root: URL) -> [(path: String, url: URL)] {
        ["Hope.store", "Hope.store-wal", "Images/a.png"].map { ($0, root.appending(path: $0)) }
    }

    func testRoundTrip() throws {
        let root = try makeTree()
        let archive = FileManager.default.temporaryDirectory.appending(path: "b-\(UUID().uuidString).hopebackup")
        try BackupArchive.write(files: files(root), to: archive, passphrase: "PASS_A", iterations: 2000)
        let out = FileManager.default.temporaryDirectory.appending(path: "bak-out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let written = try BackupArchive.read(archive, passphrase: "PASS_A", into: out)
        XCTAssertEqual(written, ["Hope.store", "Hope.store-wal", "Images/a.png"])
        for path in written {
            XCTAssertEqual(try Data(contentsOf: out.appending(path: path)), try Data(contentsOf: root.appending(path: path)), path)
        }
        // Nothing readable in the archive itself.
        let raw = try Data(contentsOf: archive)
        XCTAssertNil(raw.range(of: Data("FACT_A".utf8)))
        XCTAssertNil(raw.range(of: Data("Images/a.png".utf8)))
    }

    func testWrongPassphraseTamperingAndTruncationFail() throws {
        let root = try makeTree()
        let archive = FileManager.default.temporaryDirectory.appending(path: "b-\(UUID().uuidString).hopebackup")
        try BackupArchive.write(files: files(root), to: archive, passphrase: "PASS_A", iterations: 2000)
        func open(_ url: URL, _ pass: String) -> Error? {
            let out = FileManager.default.temporaryDirectory.appending(path: "bak-x-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            do { try BackupArchive.read(url, passphrase: pass, into: out); return nil } catch { return error }
        }
        XCTAssertEqual(open(archive, "PASS_B") as? BackupArchive.BackupError, .wrongPassphrase)
        var bytes = try Data(contentsOf: archive)
        bytes[bytes.count - 100] ^= 0xFF
        let tampered = archive.appendingPathExtension("t")
        try bytes.write(to: tampered)
        XCTAssertNotNil(open(tampered, "PASS_A"))
        // Cut off after the first chunk: the last chunk left isn't marked final.
        let full = try Data(contentsOf: archive)
        let firstLength = Int(full[34..<38].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        let cut = archive.appendingPathExtension("c")
        try full.prefix(38 + 4 + firstLength).write(to: cut)
        XCTAssertEqual(open(cut, "PASS_A") as? BackupArchive.BackupError, .damaged)
        let notBackup = archive.appendingPathExtension("n")
        try Data("hello".utf8).write(to: notBackup)
        XCTAssertEqual(open(notBackup, "PASS_A") as? BackupArchive.BackupError, .notABackup)
    }

    func testRejectsBadPaths() {
        XCTAssertFalse(BackupArchive.isSafe("../x"))
        XCTAssertFalse(BackupArchive.isSafe("/etc/x"))
        XCTAssertFalse(BackupArchive.isSafe("a//b"))
        XCTAssertTrue(BackupArchive.isSafe("Images/a.png"))
    }
}
#endif

final class PhotoContinuityTests: XCTestCase {
    let base = SceneState(scene: "waist up, wearing a blue sweater, in the kitchen, leaning on the counter, soft morning light, hair in a ponytail",
                          request: "a photo of you making coffee", framing: "waist up", style: "painterly", seed: 42,
                          width: 832, height: 1216, model: "MODEL_A")

    func testSlotsAreRead() {
        XCTAssertEqual(base.outfit, "wearing a blue sweater")
        XCTAssertEqual(base.setting, "in the kitchen")
        XCTAssertEqual(base.lighting, "soft morning light")
        XCTAssertEqual(base.hair, "hair in a ponytail")
        XCTAssertEqual(base.pose, "leaning on the counter")
    }

    func testIntent() {
        XCTAssertEqual(PhotoContinuity.intent("what are you holding in that one?", hasLastPhoto: true), .aboutLast)
        XCTAssertEqual(PhotoContinuity.intent("I love that photo", hasLastPhoto: true), .aboutLast)
        XCTAssertEqual(PhotoContinuity.intent("same but sitting down", hasLastPhoto: true), .edit)
        XCTAssertEqual(PhotoContinuity.intent("that one again but in the garden", hasLastPhoto: true), .edit)
        XCTAssertEqual(PhotoContinuity.intent("now with your hair down", hasLastPhoto: true), .edit)
        // A new place or a new outfit is a new photo, not the last one redrawn.
        XCTAssertEqual(PhotoContinuity.intent("now one in the shower", hasLastPhoto: true), .none)
        XCTAssertEqual(PhotoContinuity.intent("now send one in bed", hasLastPhoto: true), .none)
        XCTAssertEqual(PhotoContinuity.intent("change your outfit", hasLastPhoto: true), .none)
        XCTAssertEqual(PhotoContinuity.intent("send me something completely different", hasLastPhoto: true), .fresh)
        XCTAssertEqual(PhotoContinuity.intent("a new place and a new look please", hasLastPhoto: true), .fresh)
        XCTAssertEqual(PhotoContinuity.intent("how was work, NAME_A?", hasLastPhoto: true), .none)
        XCTAssertEqual(PhotoContinuity.intent("same but sitting down", hasLastPhoto: false), .none)
    }

    func testFollowsOnOnlyWhenHePointsAtTheLastPhoto() {
        let now = Date()
        // A plain new request is always fresh, however recent the last photo.
        XCTAssertFalse(PhotoContinuity.followsOn(intent: .none, lastAt: now.addingTimeInterval(-600), now: now, messagesSince: 4))
        XCTAssertFalse(PhotoContinuity.followsOn(intent: .none, lastAt: now.addingTimeInterval(-60), now: now, messagesSince: 1))
        XCTAssertTrue(PhotoContinuity.followsOn(intent: .aboutLast, lastAt: now.addingTimeInterval(-600), now: now, messagesSince: 4))
        XCTAssertFalse(PhotoContinuity.followsOn(intent: .none, lastAt: now.addingTimeInterval(-86_400), now: now, messagesSince: 4))
        XCTAssertFalse(PhotoContinuity.followsOn(intent: .none, lastAt: now.addingTimeInterval(-600), now: now, messagesSince: 80))
        XCTAssertFalse(PhotoContinuity.followsOn(intent: .fresh, lastAt: now.addingTimeInterval(-60), now: now, messagesSince: 1))
        XCTAssertTrue(PhotoContinuity.followsOn(intent: .edit, lastAt: now.addingTimeInterval(-86_400), now: now, messagesSince: 80))
        XCTAssertFalse(PhotoContinuity.followsOn(intent: .none, lastAt: nil, now: now, messagesSince: 0))
        // A follow-on carries over as words only; it never starts from the last photo's pixels (t136u).
        XCTAssertNil(PhotoContinuity.startImage(intent: .none, lastID: UUID(), lastRoot: nil))
    }

    func testMergeCarriesWhatIsNotChanged() {
        // A pose change: setting, outfit, hair and light carry over.
        let posed = PhotoContinuity.merge(previous: base, scene: "full body, sitting on a stool, smiling", request: "now sitting down")
        XCTAssertTrue(posed.contains("in the kitchen"))
        XCTAssertTrue(posed.contains("wearing a blue sweater"))
        XCTAssertTrue(posed.contains("soft morning light"))
        XCTAssertTrue(posed.contains("hair in a ponytail"))
        XCTAssertFalse(posed.contains("leaning on the counter"))
        // He changes the outfit: the old one isn't carried.
        let dressed = PhotoContinuity.merge(previous: base, scene: "waist up, smiling", request: "same but in a red jacket")
        XCTAssertFalse(dressed.contains("blue sweater"))
        XCTAssertTrue(dressed.contains("in the kitchen"))
        // A new setting written in the scene wins over the old one.
        let moved = PhotoContinuity.merge(previous: base, scene: "waist up, on the balcony at sunset", request: "go outside")
        XCTAssertFalse(moved.contains("in the kitchen"))
        XCTAssertTrue(moved.contains("wearing a blue sweater"), moved + " / " + "\(PhotoContinuity.changed(by: "go outside"))")
    }

    func testInstructionAndContextAreNeutral() {
        let edit = PhotoContinuity.instruction(previous: base, intent: .edit)
        XCTAssertTrue(edit.contains(base.scene))
        XCTAssertTrue(edit.contains("change only what he asks for"))
        let follow = PhotoContinuity.instruction(previous: base, intent: .none)
        XCTAssertTrue(follow.contains("follows on"))
        let line = PhotoContinuity.contextLine(base, minutesAgo: 5, intent: .aboutLast)
        XCTAssertTrue(line.contains("5 minutes ago"))
        XCTAssertTrue(line.contains("he means this photo"))
    }

    func testStateRoundTrips() throws {
        let data = try JSONEncoder().encode(base)
        XCTAssertEqual(try JSONDecoder().decode(SceneState.self, from: data), base)
    }
}

final class RedditLinkTests: XCTestCase {
    func url(_ s: String) -> URL { URL(string: s)! }

    func testTargets() {
        XCTAssertEqual(RedditLink.target(url("https://www.reddit.com/r/SUB_A/comments/abc123/a_cat_jumping/")),
                       .post(json: url("https://www.reddit.com/comments/abc123/.json?raw_json=1")))
        XCTAssertEqual(RedditLink.target(url("https://old.reddit.com/comments/abc123")),
                       .post(json: url("https://www.reddit.com/comments/abc123/.json?raw_json=1")))
        XCTAssertEqual(RedditLink.target(url("https://redd.it/abc123")), .post(json: url("https://www.reddit.com/comments/abc123/.json?raw_json=1")))
        XCTAssertEqual(RedditLink.target(url("https://i.redd.it/xyz.gif")), .file(url("https://i.redd.it/xyz.gif")))
        XCTAssertEqual(RedditLink.target(url("https://preview.redd.it/xyz.gif?format=mp4&s=1")), .file(url("https://preview.redd.it/xyz.gif?format=mp4&s=1")))
        XCTAssertEqual(RedditLink.target(url("https://v.redd.it/vid123/DASH_480.mp4")), .resolve(url("https://v.redd.it/vid123")))
        XCTAssertEqual(RedditLink.target(url("https://www.reddit.com/r/SUB_A/s/share1")), .resolve(url("https://www.reddit.com/r/SUB_A/s/share1")))
        XCTAssertNil(RedditLink.target(url("https://example.com/r/SUB_A/comments/abc123")))
        XCTAssertNil(RedditLink.target(url("https://www.reddit.com/r/SUB_A/")))
    }

    func listing(_ post: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: [["kind": "Listing", "data": ["children": [["kind": "t3", "data": post]]]], ["kind": "Listing", "data": ["children": []]]])
    }

    func testRedditVideo() throws {
        let found = try RedditLink.media(json: listing([
            "title": "A cat jumping",
            "secure_media": ["reddit_video": ["fallback_url": "https://v.redd.it/vid123/DASH_720.mp4?source=fallback", "width": 1280, "height": 720]],
        ]))
        XCTAssertEqual(found.first?.kind, .video)
        XCTAssertEqual(found.first?.url.host, "v.redd.it")
        XCTAssertEqual(found.first?.width, 1280)
    }

    func testDirectGIFComesFirstAndEntitiesAreDecoded() throws {
        let found = try RedditLink.media(json: listing([
            "url_overridden_by_dest": "https://i.redd.it/xyz.gif",
            "preview": ["images": [["source": ["url": "https://preview.redd.it/xyz.gif?a=1&amp;b=2", "width": 400, "height": 300],
                                    "variants": ["mp4": ["source": ["url": "https://preview.redd.it/xyz.gif?format=mp4&amp;s=1", "width": 400, "height": 300]]]]]],
        ]))
        XCTAssertEqual(found.map(\.kind), [.gif, .video])
        XCTAssertEqual(found[1].url.absoluteString, "https://preview.redd.it/xyz.gif?format=mp4&s=1")
    }

    func testGalleryKeepsOrder() throws {
        let found = try RedditLink.media(json: listing([
            "is_gallery": true,
            "gallery_data": ["items": [["media_id": "m2"], ["media_id": "m1"]]],
            "media_metadata": [
                "m1": ["status": "valid", "s": ["u": "https://preview.redd.it/m1.jpg?a=1&amp;b=2", "x": 800, "y": 600]],
                "m2": ["status": "valid", "s": ["gif": "https://i.redd.it/m2.gif", "mp4": "https://preview.redd.it/m2.gif?format=mp4", "x": 320, "y": 240]],
            ],
        ]))
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].label, "Item 1 of 2")
        XCTAssertEqual(found[0].kind, .video)
        XCTAssertEqual(found[1].url.absoluteString, "https://preview.redd.it/m1.jpg?a=1&b=2")
    }

    func testCrosspostRemovedAndNoMedia() throws {
        let cross = try RedditLink.media(json: listing([
            "crosspost_parent_list": [["secure_media": ["reddit_video": ["fallback_url": "https://v.redd.it/orig/DASH_480.mp4"]]]],
        ]))
        XCTAssertEqual(cross.first?.url.absoluteString, "https://v.redd.it/orig/DASH_480.mp4")
        XCTAssertThrowsError(try RedditLink.media(json: listing(["removed_by_category": "deleted", "url": "https://i.redd.it/x.gif"]))) {
            XCTAssertEqual($0 as? RedditLink.Failure, .removed)
        }
        XCTAssertThrowsError(try RedditLink.media(json: listing(["title": "Just text", "selftext": "FACT_A"]))) {
            XCTAssertEqual($0 as? RedditLink.Failure, .noMedia)
        }
        XCTAssertThrowsError(try RedditLink.media(json: Data("[]".utf8))) { XCTAssertEqual($0 as? RedditLink.Failure, .notAPost) }
        XCTAssertEqual(RedditLink.failure(status: 403), .privateOrGone)
        XCTAssertNil(RedditLink.failure(status: 500))
    }

    func testVideoLimits() {
        XCTAssertEqual(VideoGIFLimits.times(duration: 3).count, 30)
        XCTAssertEqual(VideoGIFLimits.times(duration: 60).count, VideoGIFLimits.maxFrames)
        XCTAssertLessThanOrEqual(VideoGIFLimits.times(duration: 60).last!, VideoGIFLimits.maxSeconds)
        XCTAssertTrue(VideoGIFLimits.times(duration: 0).isEmpty)
        let s = VideoGIFLimits.size(width: 1920, height: 1080)
        XCTAssertEqual(s.width, 480)
        XCTAssertEqual(s.height, 270)
        XCTAssertEqual(VideoGIFLimits.size(width: 200, height: 100).width, 200)
    }
}

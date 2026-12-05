import XCTest
@testable import HopeCore

final class HerVoiceTests: XCTestCase {
    private func file(_ path: String) -> PrivateModelManifest.File {
        PrivateModelManifest.File(asset: path.replacingOccurrences(of: "/", with: "--"), path: path, size: 10, sha256: String(repeating: "a", count: 64))
    }

    private func manifest(voices: [String] = ["af_heart", "af_bella"], extra: [String] = []) -> HerVoice.Manifest {
        let paths = ["KokoroRuntimeManifest.json", "coreml/MODEL_A.mlpackage/Manifest.json", "runtime/vocab.json"]
            + voices.map { "voices/\($0).bin" } + extra
        return HerVoice.Manifest(format: 1, name: "NAME_A", voices: voices, files: paths.map(file))
    }

    func testGoodManifestHasNoProblems() {
        XCTAssertEqual(manifest().problems, [])
        XCTAssertEqual(manifest().totalBytes, 50)
    }

    func testManifestRejectsEscapingPaths() {
        for bad in ["../x", "/abs", "coreml//x", "a/./b", "a\\b"] {
            XCTAssertTrue(manifest(extra: [bad]).problems.contains("bad path \(bad)"), bad)
        }
    }

    func testManifestNeedsListedVoicesAndDefault() {
        var m = manifest(voices: ["af_bella"])
        XCTAssertTrue(m.problems.contains("missing voice af_heart"))
        m = HerVoice.Manifest(format: 1, name: "NAME_A", voices: ["af_heart", "af_sky"],
                              files: manifest().files)
        XCTAssertTrue(m.problems.contains("missing voice af_sky"))
    }

    func testManifestNeedsRuntimeAndModels() {
        let m = HerVoice.Manifest(format: 2, name: "NAME_A", voices: ["af_heart"], files: [file("voices/af_heart.bin")])
        XCTAssertTrue(m.problems.contains("unknown format 2"))
        XCTAssertTrue(m.problems.contains("missing KokoroRuntimeManifest.json"))
        XCTAssertTrue(m.problems.contains("missing the Core ML models"))
    }

    func testAvailableKeepsOrderAndOnlyShippedVoices() {
        XCTAssertEqual(HerVoice.available(in: ["bf_emma", "af_heart", "zz_none"]).map(\.id), ["af_heart", "bf_emma"])
        XCTAssertEqual(HerVoice.option("nope").id, HerVoice.defaultVoiceID)
        XCTAssertTrue(HerVoice.options.allSatisfy { $0.id.hasPrefix("af_") || $0.id.hasPrefix("bf_") })
    }

    func testSpokenTextDropsActionsEmojiLinksAndMarks() {
        XCTAssertEqual(HerVoice.spokenText("*TOKEN_A* WORD_A WORD_B 😊"), "WORD_A WORD_B")
        XCTAssertEqual(HerVoice.spokenText("WORD_A (TOKEN_A) WORD_B"), "WORD_A WORD_B")
        XCTAssertEqual(HerVoice.spokenText("WORD_A https://example.com/x WORD_B"), "WORD_A WORD_B")
        XCTAssertEqual(HerVoice.spokenText("**WORD_A** WORD_B ~"), "WORD_B")
        XCTAssertEqual(HerVoice.spokenText("WORD_A ❤️ WORD_B 👍🏽"), "WORD_A WORD_B")
        XCTAssertEqual(HerVoice.spokenText("  WORD_A\n\nWORD_B  "), "WORD_A WORD_B")
    }

    func testSpokenTextEmptyWhenNothingToSay() {
        XCTAssertEqual(HerVoice.spokenText("*TOKEN_A*"), "")
        XCTAssertEqual(HerVoice.spokenText("😊😊"), "")
        XCTAssertEqual(HerVoice.spokenText("..."), "")
    }

    func testSpokenTextKeepsPunctuationAndNumbers() {
        XCTAssertEqual(HerVoice.spokenText("WORD_A, 3 WORD_B? WORD_C!"), "WORD_A, 3 WORD_B? WORD_C!")
    }

    func testCapEndsOnSentence() {
        let sentence = String(repeating: "x", count: 50) + ". "
        let long = String(repeating: sentence, count: 40)
        let capped = HerVoice.capped(long, at: 120)
        XCTAssertTrue(capped.hasSuffix("."))
        XCTAssertLessThanOrEqual(capped.count, 120)
        XCTAssertEqual(HerVoice.capped("short", at: 120), "short")
        let words = String(repeating: "word ", count: 100)
        XCTAssertTrue(HerVoice.capped(words, at: 50).hasSuffix("…"))
    }

    func testAutoReadRules() {
        XCTAssertEqual(HerVoice.autoRead(enabled: true, installed: true, inBackground: false, heat: .fair, text: "WORD_A"), .speak)
        XCTAssertEqual(HerVoice.autoRead(enabled: false, installed: true, inBackground: false, heat: .fair, text: "WORD_A"), .skip("read aloud is off"))
        XCTAssertEqual(HerVoice.autoRead(enabled: true, installed: false, inBackground: false, heat: .fair, text: "WORD_A"), .skip("her voice isn't downloaded"))
        XCTAssertEqual(HerVoice.autoRead(enabled: true, installed: true, inBackground: true, heat: .fair, text: "WORD_A"), .skip("Hope isn't on screen"))
        XCTAssertEqual(HerVoice.autoRead(enabled: true, installed: true, inBackground: false, heat: .serious, text: "WORD_A"), .skip("the phone is hot"))
        XCTAssertEqual(HerVoice.autoRead(enabled: true, installed: true, inBackground: false, heat: .nominal, text: "😊"), .skip("nothing to say"))
        XCTAssertTrue(HerVoice.tapAllowed(heat: .serious))
        XCTAssertFalse(HerVoice.tapAllowed(heat: .critical))
    }

    // MARK: Guide

    private func steps(_ download: ModelGuide.DownloadPhase, chosen: Bool = false, spoke: Bool = false, auto: Bool = false) -> [ModelGuide.Step] {
        ModelGuide.voiceSteps(.init(sizeText: "200 MB", download: download, voiceChosen: chosen, voiceName: "NAME_A", spoke: spoke, readAloud: auto))
    }

    func testVoiceGuideStartsWithDownload() {
        let s = steps(.missing)
        XCTAssertEqual(s.map(\.id), ["download", "checksum", "pick", "hear", "auto"])
        XCTAssertEqual(s.map(\.mark), [.now, .todo, .todo, .todo, .todo])
        XCTAssertEqual(s[0].action, .download)
        XCTAssertFalse(ModelGuide.isComplete(s))
    }

    func testVoiceGuideDownloadingAndFailure() {
        XCTAssertEqual(steps(.downloading(0.5, nil))[0].action, .stop)
        XCTAssertTrue(steps(.downloading(0.5, nil))[0].detail.hasPrefix("50%"))
        XCTAssertEqual(steps(.failed("FAIL_A."))[0].action, .retry)
        XCTAssertEqual(steps(.checking).map(\.mark).prefix(2), [.done, .now])
    }

    func testVoiceGuideAsksToPickThenHear() {
        var s = steps(.ready)
        XCTAssertEqual(s.map(\.mark), [.done, .done, .now, .todo, .todo])
        XCTAssertEqual(s[2].action, .chooseVoice)
        s = steps(.ready, chosen: true)
        XCTAssertEqual(s.map(\.mark), [.done, .done, .done, .now, .todo])
        XCTAssertEqual(s[3].action, .gotIt)
        XCTAssertTrue(s[2].detail.hasPrefix("NAME_A"))
    }

    func testVoiceGuideCompleteWithoutReadAloud() {
        let s = steps(.ready, chosen: true, spoke: true)
        XCTAssertTrue(ModelGuide.isComplete(s))
        XCTAssertTrue(s[4].optional)
        XCTAssertEqual(steps(.ready, chosen: true, spoke: true, auto: true)[4].mark, .done)
        XCTAssertEqual(ModelGuide.progress(s).total, 4)
    }

    func testSpokeBeforePickingIsNotDone() {
        XCTAssertEqual(steps(.ready, spoke: true)[3].mark, .todo)
    }
}

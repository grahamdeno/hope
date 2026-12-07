import XCTest
@testable import HopeCore

final class PromptTidyTests: XCTestCase {
    func testTrailingConnectivesAndFragmentsComeOff() {
        XCTAssertEqual(ImagePrompt.tidied("NAME_A and, in this, FACT_A., in this room"), "NAME_A, FACT_A, in this room")
        XCTAssertTrue(ImagePrompt.isFragment("in this"))
        XCTAssertTrue(ImagePrompt.isFragment("NAME_A and"))
        XCTAssertFalse(ImagePrompt.isFragment("in this room"))
    }

    /// Her own look words never become a negative, nor do fragments, even when deleted photos carried them.
    func testDeletedPhotosNeverTurnHerLookOrFragmentsNegative() {
        let rejected = Array(repeating: "\(CharacterModel.look), in this, FACT_A and, FACT_B", count: 3)
        let avoid = HeartBias.disfavored(rejected: rejected, hearted: [], current: "FACT_C")
        XCTAssertFalse(avoid.contains("brown eyes"))
        XCTAssertFalse(avoid.contains("late 20s"))
        XCTAssertFalse(avoid.contains(CharacterModel.trigger))
        XCTAssertFalse(avoid.contains("in this"))
        XCTAssertFalse(avoid.contains("fact_a and"))
        XCTAssertTrue(avoid.contains("fact_b"))
    }

    /// A photo-real picture with a starting image keeps the photo style, never the illustrated reference words.
    func testPhotoRealReferenceKeepsPhotoStyle() {
        guard case .ok(let prompt, _) = ImagePrompt.build(appearance: "", scene: "FACT_A", hasReference: true, illustrated: false, style: .realistic) else {
            return XCTFail("expected ok")
        }
        XCTAssertFalse(prompt.contains(ImagePrompt.referenceStyle))
        XCTAssertTrue(prompt.hasPrefix(ImagePrompt.adultPrefix))
    }

    /// A plain face request leaves her photo line's intimate words out; her expression stays as written.
    /// The intimate word is taken from the app's own list, so no such word is written here.
    func testPlainFaceRequestDropsIntimateScenePieces() {
        let term = ChildrenGuard.sexualTerms.first { !$0.contains(" ") }!
        let scene = "close-up, SCENE_A, eyes closed, \(term) FACT_A"
        guard case .ok(let prompt, _) = ChatPhotoRecipe.outcome(appearance: "LOOK_A", scene: scene,
                                                               request: "send me a photo of your face", enabled: true) else {
            return XCTFail("refused")
        }
        XCTAssertFalse(prompt.lowercased().contains(term), prompt)
        XCTAssertTrue(prompt.lowercased().contains("scene_a"), prompt)
        XCTAssertTrue(prompt.contains("eyes closed"), prompt)
    }

    func testIntimateFaceRequestKeepsHerScene() {
        let term = ChildrenGuard.sexualTerms.first { !$0.contains(" ") }!
        guard case .ok(let prompt, _) = ChatPhotoRecipe.outcome(appearance: "LOOK_A", scene: "close-up, SCENE_A, \(term) FACT_A",
                                                               request: "send me a photo of your face \(term)", enabled: true) else {
            return XCTFail("refused")
        }
        XCTAssertTrue(prompt.lowercased().contains(term), prompt)
    }

    func testTyposAndHerOwnWordsAreCleaned() {
        XCTAssertEqual(ImagePrompt.requestTerms("Send em a photo of your face"), "face")
        XCTAssertEqual(ImagePrompt.inHerWords("of my smiling face, in this room"), "her smiling face, in this room")
    }

    /// A learned negative never contradicts the prompt.
    func testLearnedNegativesNeverOverlapThePrompt() {
        XCTAssertEqual(ImagePrompt.withoutOverlap(["fact_a", "FACT_B coat"], prompt: "in this FACT_A"), ["FACT_B coat"])
        XCTAssertEqual(ImagePrompt.withoutOverlap(["photorealistic FACT_D", "FACT_E"], prompt: "SCENE_A"), ["FACT_E"])
        guard case .ok(_, let negative) = ImagePrompt.build(appearance: "", scene: "in this FACT_A", avoid: ["FACT_A", "FACT_C"]) else {
            return XCTFail("refused")
        }
        XCTAssertFalse(negative.lowercased().contains("fact_a"), negative)
        XCTAssertTrue(negative.contains("FACT_C"), negative)
    }

    /// A close-up's negative doesn't push away "cropped" and keeps the under-18 terms first.
    func testCloseUpNegativeKeepsMinorTermsFirstAndNoCropped() {
        let row = DirectorRow(people: [.her()], camera: .init(shot: .closeUp))
        let negative = ImagePrompt.negative(for: .closeUp, director: DirectorSheet.negativeTerms(row))
        XCTAssertTrue(negative.hasPrefix("child, children, kid, teen"), negative)
        XCTAssertFalse(negative.contains("cropped"), negative)
        XCTAssertFalse(negative.contains("2girls"), negative)
        XCTAssertTrue(negative.contains("bad anatomy"), negative)
    }

    /// His words lead: her pieces about the same thing as his request are dropped.
    func testHisRequestWinsOverHerLine() {
        let her = "eyes closed, SCENE_A, on the bed, dim red light"
        XCTAssertEqual(ImagePrompt.underHisRequest(her, request: "eyes open show me your face"), "SCENE_A, on the bed, dim red light")
        XCTAssertEqual(ImagePrompt.underHisRequest(her, request: "send me a pic in the kitchen"), "eyes closed, SCENE_A, dim red light")
        XCTAssertEqual(ImagePrompt.underHisRequest(her, request: "in bright sunlight please"), "eyes closed, SCENE_A, on the bed")
    }

    func testBareRequestAndTypedCaptionKeepHerLine() {
        let her = "eyes closed, SCENE_A, on the bed"
        XCTAssertEqual(ImagePrompt.underHisRequest(her, request: "send me a pic"), her)
        XCTAssertEqual(ImagePrompt.underHisRequest("FACT_A, on the bed", request: "FACT_A, on the bed"), "FACT_A, on the bed")
    }

    func testNonIntimateRequestDropsHerIntimatePieces() {
        let term = ChildrenGuard.sexualTerms.first { !$0.contains(" ") }!
        XCTAssertEqual(ImagePrompt.underHisRequest("SCENE_A, \(term) FACT_A", request: "a pic of you reading"), "SCENE_A")
        XCTAssertEqual(ImagePrompt.underHisRequest("SCENE_A, \(term) FACT_A", request: "a pic of you \(term)"), "SCENE_A, \(term) FACT_A")
    }
}

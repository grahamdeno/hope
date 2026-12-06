import XCTest
@testable import HopeCore

final class CharacterModelTests: XCTestCase {
    func testCharacterModelIsAPrivateReleaseWithItsTriggerFirst() {
        let spec = ImageModelCatalog.spec(.character)
        XCTAssertEqual(spec.kind, .character)
        XCTAssertTrue(spec.isXL)
        // wren-photo-v1 is photo-real: plain photo prompts, no anime tags.
        XCTAssertFalse(spec.illustrated)
        XCTAssertTrue(spec.supportsReference)
        XCTAssertTrue(ImageModelSpec.Kind.character.isPrivateRelease)
        XCTAssertFalse(ImageModelSpec.Kind.wai17.isPrivateRelease)
        XCTAssertEqual(CharacterModel.tag, "wren-photo-v1")
        XCTAssertEqual(CharacterModel.appearance(for: .wai17, saved: "LOOK_A"), "LOOK_A")
        let look = CharacterModel.appearance(for: .character, saved: "LOOK_A")
        XCTAssertTrue(look.hasPrefix("hopechar"))
        XCTAssertFalse(look.contains("LOOK_A"))
        XCTAssertFalse(ImagePrompt.mentionsMinor(look))
    }

    func testTriggerSurvivesThePromptAndTheRulesStillApply() {
        guard case .ok(let prompt, let negative) = ImagePrompt.build(appearance: CharacterModel.look, scene: "SCENE_A in a cafe",
                                                                     request: "a photo of you", illustrated: true) else {
            return XCTFail("refused")
        }
        XCTAssertTrue(prompt.contains("hopechar"), prompt)
        XCTAssertTrue(prompt.contains("adult"), prompt)
        XCTAssertFalse(negative.isEmpty)
        guard case .ok(let panel, _) = ImagePrompt.build(appearance: CharacterModel.look, scene: "SCENE_A, she waves",
                                                         illustrated: true, sceneFirst: true) else { return XCTFail("refused") }
        XCTAssertTrue(panel.contains("hopechar"), panel)
        XCTAssertEqual(ImagePrompt.build(appearance: CharacterModel.look, scene: "with a child", illustrated: true), .refused)
    }

    /// On the photo-real character model her photo prompt opens with her trigger word and an adult
    /// marker, carries her age words, and still refuses a minor. Placeholder scene only.
    func testPhotoRealCharacterPromptKeepsTriggerAndAdultMarker() {
        let spec = ImageModelCatalog.character
        guard case .ok(let prompt, let negative) = ChatPhotoRecipe.outcome(
            appearance: CharacterModel.look, scene: "SCENE_A", request: "send me a pic",
            enabled: true, illustrated: spec.illustrated, trigger: CharacterModel.trigger) else { return XCTFail("refused") }
        XCTAssertTrue(prompt.contains("hopechar"), prompt)
        XCTAssertTrue(prompt.contains("adult woman"), prompt)
        XCTAssertTrue(prompt.contains(CharacterModel.ageTag), prompt)
        XCTAssertFalse(prompt.contains("masterpiece"), prompt)
        XCTAssertFalse(prompt.contains("1girl"), prompt)
        XCTAssertTrue(negative.hasPrefix("child, children, kid, teen, teenager, minor, underage"), negative)
        XCTAssertEqual(ChatPhotoRecipe.outcome(appearance: CharacterModel.look, scene: "SCENE_A with a teen", request: "send me a pic",
                                               enabled: true, illustrated: spec.illustrated, trigger: CharacterModel.trigger), .refused)
    }

    func testPhotoRealCharacterAlwaysDrawsRealistic() {
        XCTAssertEqual(CharacterModel.style(for: .character, saved: "painterly"), .realistic)
        XCTAssertEqual(CharacterModel.style(for: .character, saved: nil), .realistic)
        XCTAssertEqual(CharacterModel.style(for: .privateModel, saved: "painterly"), .painterly)
        XCTAssertEqual(CharacterModel.style(for: .wai17, saved: "realistic"), .realistic)
        XCTAssertEqual(CharacterModel.style(for: .sdxl, saved: nil), .painterly)
    }

    /// The ready marker on disk is not enough. `characterModelTag` has to be this build's release,
    /// or the phone keeps the older character model and never downloads the new one.
    func testAnOlderInstalledCharacterReleaseIsReplaced() {
        XCTAssertEqual(CharacterModel.tag, "wren-photo-v1")
        XCTAssertEqual(CharacterModel.installedTagKey, "characterModelTag")
        XCTAssertEqual(CharacterModel.installedTagKey, "\(ImageModelSpec.Kind.character.rawValue)ModelTag")
        XCTAssertEqual(CharacterModel.downloadBytes, 3_120_919_989)
        XCTAssertTrue(CharacterModel.needsReplacing(installedTag: nil))
        XCTAssertTrue(CharacterModel.needsReplacing(installedTag: ""))
        XCTAssertTrue(CharacterModel.needsReplacing(installedTag: "   "))
        XCTAssertTrue(CharacterModel.needsReplacing(installedTag: "illustrated-v2-char"))
        XCTAssertTrue(CharacterModel.needsReplacing(installedTag: "illustrated-v2-char2"))
        XCTAssertTrue(CharacterModel.needsReplacing(installedTag: "illustrated-v2-premium-e06"))
        XCTAssertFalse(CharacterModel.needsReplacing(installedTag: CharacterModel.tag))
        XCTAssertFalse(CharacterModel.needsReplacing(installedTag: " \(CharacterModel.tag) "))
        XCTAssertFalse(CharacterModel.isInstalledCurrent(filesPresent: true, installedTag: "illustrated-v2-char"))
        XCTAssertFalse(CharacterModel.isInstalledCurrent(filesPresent: false, installedTag: CharacterModel.tag))
        XCTAssertTrue(CharacterModel.isInstalledCurrent(filesPresent: true, installedTag: CharacterModel.tag))
    }

    /// The anime-trained upscaler runs only on illustrated models; photo-real Wren and SDXL skip it.
    func testUpscalerOnlyOnIllustratedModels() {
        XCTAssertFalse(ImageModelCatalog.character.sharpensWithUpscaler)
        XCTAssertFalse(ImageModelCatalog.sdxl.sharpensWithUpscaler)
        XCTAssertTrue(ImageModelCatalog.wai17.sharpensWithUpscaler)
        XCTAssertTrue(ImageModelCatalog.privateModel.sharpensWithUpscaler)
    }
}

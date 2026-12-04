import XCTest
@testable import HopeCore

final class CharacterModelTests: XCTestCase {
    func testCharacterModelIsAPrivateReleaseWithItsTriggerFirst() {
        let spec = ImageModelCatalog.spec(.character)
        XCTAssertEqual(spec.kind, .character)
        XCTAssertTrue(spec.isXL)
        XCTAssertTrue(spec.illustrated)
        XCTAssertTrue(spec.supportsReference)
        XCTAssertTrue(ImageModelSpec.Kind.character.isPrivateRelease)
        XCTAssertFalse(ImageModelSpec.Kind.wai17.isPrivateRelease)
        XCTAssertEqual(CharacterModel.tag, "illustrated-v2-premium-e06")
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

    /// The ready marker on disk is not enough. `characterModelTag` has to be this build's release,
    /// or the phone keeps the older character model and never downloads the new one.
    func testAnOlderInstalledCharacterReleaseIsReplaced() {
        XCTAssertEqual(CharacterModel.tag, "illustrated-v2-premium-e06")
        XCTAssertEqual(CharacterModel.installedTagKey, "characterModelTag")
        XCTAssertEqual(CharacterModel.installedTagKey, "\(ImageModelSpec.Kind.character.rawValue)ModelTag")
        XCTAssertEqual(CharacterModel.downloadBytes, 3_117_637_324)
        XCTAssertTrue(CharacterModel.needsReplacing(installedTag: nil))
        XCTAssertTrue(CharacterModel.needsReplacing(installedTag: ""))
        XCTAssertTrue(CharacterModel.needsReplacing(installedTag: "   "))
        XCTAssertTrue(CharacterModel.needsReplacing(installedTag: "illustrated-v2-char"))
        XCTAssertTrue(CharacterModel.needsReplacing(installedTag: "illustrated-v2-char2"))
        XCTAssertFalse(CharacterModel.needsReplacing(installedTag: CharacterModel.tag))
        XCTAssertFalse(CharacterModel.needsReplacing(installedTag: " \(CharacterModel.tag) "))
        XCTAssertFalse(CharacterModel.isInstalledCurrent(filesPresent: true, installedTag: "illustrated-v2-char"))
        XCTAssertFalse(CharacterModel.isInstalledCurrent(filesPresent: false, installedTag: CharacterModel.tag))
        XCTAssertTrue(CharacterModel.isInstalledCurrent(filesPresent: true, installedTag: CharacterModel.tag))
    }
}

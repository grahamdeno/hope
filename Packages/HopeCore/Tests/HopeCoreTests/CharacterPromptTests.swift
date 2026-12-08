import XCTest
@testable import HopeCore

/// Her character model gets her trained age tag in place of "mature female" (which pulls the base
/// toward a heavier build). Quality tags stay the base's own. The adult marker, the minor checks and
/// the negative's minor terms are unchanged.
/// Placeholder tokens only.
final class CharacterPromptTests: XCTestCase {
    private let minorPrefix = "child, children, kid, teen, teenager, minor, underage"

    private func chatPhoto(trigger: String?, style: ImagePrompt.Style = .painterly) -> (String, String) {
        guard case .ok(let prompt, let negative) = ChatPhotoRecipe.outcome(
            appearance: trigger == nil ? "LOOK_A" : CharacterModel.look, scene: "SCENE_A", request: "send me a pic",
            enabled: true, illustrated: true, artStyle: style, trigger: trigger
        ) else {
            XCTFail("refused")
            return ("", "")
        }
        return (prompt, negative)
    }

    func testHerCharacterModelUsesHerTrainedWords() {
        for style in ImagePrompt.Style.allCases {
            let (prompt, negative) = chatPhoto(trigger: CharacterModel.trigger, style: style)
            XCTAssertTrue(prompt.hasPrefix("hopechar, 1girl, solo, adult woman, " + CharacterModel.ageTag), prompt)
            XCTAssertFalse(prompt.contains("mature female"), prompt)
            XCTAssertTrue(prompt.contains("masterpiece"), prompt)
            XCTAssertEqual(prompt.components(separatedBy: CharacterModel.ageTag).count - 1, 1, prompt)
            XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)
            // The negative still leads with the minor and youth terms.
            XCTAssertTrue(negative.hasPrefix(minorPrefix), negative)
            XCTAssertTrue(negative.contains("chibi"), negative)
        }
    }

    func testOtherIllustratedModelsKeepTheMatureTagAndQualityTags() {
        let (prompt, _) = chatPhoto(trigger: nil)
        XCTAssertTrue(prompt.contains(ImagePrompt.illustratedAdultTags), prompt)
        XCTAssertTrue(prompt.hasSuffix(ImagePrompt.illustratedStyle), prompt)
    }

    func testCastOpeningsKeepAnAdultMarker() {
        let her = DirectorRow(people: [.her()])
        XCTAssertEqual(DirectorSheet.castTags(her, illustrated: true, trigger: CharacterModel.trigger),
                       ["hopechar", "1girl", "solo", "adult woman", CharacterModel.ageTag])
        XCTAssertEqual(DirectorSheet.castTags(her, illustrated: true),
                       ["1girl", "solo", "adult woman", ImagePrompt.illustratedAdultTags])
    }

    func testAComicKeepsItsLockedStyle() {
        let style = ImagePrompt.illustratedStyle + ", " + Comics.Look.styleTags
        let row = DirectorRow(people: [.her()], action: "ACTION_A")
        guard case .ok(let prompt, _) = ImagePrompt.build(appearance: CharacterModel.look, scene: "SCENE_A", illustrated: true,
                                                          styleOverride: style, sceneFirst: true, director: row,
                                                          trigger: CharacterModel.trigger) else { return XCTFail("refused") }
        XCTAssertTrue(prompt.contains("masterpiece"), prompt)
        XCTAssertTrue(prompt.contains(CharacterModel.ageTag), prompt)
    }

    func testAMinorIsStillRefused() {
        let made = ChatPhotoRecipe.outcome(appearance: CharacterModel.look, scene: "SCENE_A with a teen", request: "send me a pic",
                                           enabled: true, illustrated: true, trigger: CharacterModel.trigger)
        XCTAssertEqual(made, .refused)
    }

    // Her character model knows her hair and eye color: only his words change them.
    func testHerLineCannotRecolorHerOnTheCharacterModel() {
        func prompt(_ request: String) -> String {
            guard case .ok(let prompt, _) = ChatPhotoRecipe.outcome(
                appearance: CharacterModel.look, scene: "long blonde hair, green eyes, SCENE_A", request: request,
                enabled: true, illustrated: false, artStyle: .realistic, trigger: CharacterModel.trigger
            ) else { XCTFail("refused"); return "" }
            return prompt
        }
        let plain = prompt("send me a pic")
        XCTAssertFalse(plain.contains("blonde"), plain)
        XCTAssertFalse(plain.contains("green eyes"), plain)
        XCTAssertTrue(plain.contains("SCENE_A"), plain)
        XCTAssertTrue(prompt("send me a pic with blonde hair").contains("blonde"))
        XCTAssertEqual(ImagePrompt.withoutLookColors("dark brown hair, SCENE_A, red hair, messy bun"), "SCENE_A, messy bun")
    }
}

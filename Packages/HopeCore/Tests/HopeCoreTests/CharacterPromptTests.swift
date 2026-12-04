import XCTest
@testable import HopeCore

/// Her character model is prompted in the words her training captions used: her trained age tag in
/// place of "mature female", and "photorealistic, slim body, light freckles" in place of the anime
/// quality tags. The adult marker, the minor checks and the negative's minor terms are unchanged.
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
            XCTAssertTrue(prompt.hasPrefix("hopechar, 1girl, solo, adult woman, mid 30s"), prompt)
            XCTAssertFalse(prompt.contains("mature female"), prompt)
            XCTAssertFalse(prompt.contains("masterpiece"), prompt)
            XCTAssertTrue(prompt.hasSuffix(CharacterModel.style), prompt)
            XCTAssertEqual(prompt.components(separatedBy: "mid 30s").count - 1, 1, prompt)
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
        XCTAssertFalse(prompt.contains("photorealistic"), prompt)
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
        XCTAssertFalse(prompt.contains("photorealistic"), prompt)
    }

    func testAMinorIsStillRefused() {
        let made = ChatPhotoRecipe.outcome(appearance: CharacterModel.look, scene: "SCENE_A with a teen", request: "send me a pic",
                                           enabled: true, illustrated: true, trigger: CharacterModel.trigger)
        XCTAssertEqual(made, .refused)
    }
}

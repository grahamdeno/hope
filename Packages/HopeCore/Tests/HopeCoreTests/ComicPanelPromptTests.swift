import XCTest
@testable import HopeCore

/// His report: comic panel pictures didn't match the script (build 16).
final class ComicPanelPromptTests: XCTestCase {
    let longLook = "LOOK_A1 LOOK_A2 LOOK_A3 LOOK_A4 LOOK_A5 LOOK_A6 LOOK_A7 LOOK_A8 LOOK_A9 LOOK_A10 LOOK_A11 LOOK_A12 "
        + "LOOK_A13 LOOK_A14 LOOK_A15 LOOK_A16 LOOK_A17 LOOK_A18 LOOK_A19 LOOK_A20"

    private func prompt(_ panel: Comics.Panel, others: [Comics.Character] = []) -> String {
        let style = ImagePrompt.illustratedStyle + ", " + Comics.Look.styleTags
        guard case .ok(let prompt, _) = ImagePrompt.build(appearance: longLook, scene: Comics.panelScene(panel, others: others),
                                                          request: panel.framing.keywords, illustrated: true,
                                                          styleOverride: style, sceneFirst: true) else {
            XCTFail("expected ok")
            return ""
        }
        return prompt
    }

    func testPanelActionSurvivesTheTokenCut() {
        let panel = Comics.Panel(scene: "ACTION_A rooftop at night, ACTION_B leaning on the railing, ACTION_C city lights below",
                                 framing: .fullBody)
        let text = prompt(panel)
        for word in ["ACTION_A", "ACTION_B", "ACTION_C", "rooftop", "railing"] { XCTAssertTrue(text.contains(word), "\(word) cut: \(text)") }
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(text), ImagePrompt.clipBudget)
        // The action comes before her look, and her look is kept short.
        let action = text.range(of: "ACTION_A")!.lowerBound
        let look = text.range(of: "LOOK_A1")!.lowerBound
        XCTAssertLessThan(action, look)
        XCTAssertFalse(text.contains("LOOK_A20"))
    }

    func testOthersInThePanelDontPushTheActionOut() {
        let other = Comics.Character(name: "NAME_B", look: longLook.replacingOccurrences(of: "LOOK_A", with: "LOOK_B"))
        let panel = Comics.Panel(scene: "NAME_B hands her ACTION_D a glowing map in a crowded market", framing: .waistUp)
        let text = prompt(panel, others: [other])
        for word in ["ACTION_D", "map", "market", "an adult man (LOOK_B1"] { XCTAssertTrue(text.contains(word), "\(word) cut: \(text)") }
        XCTAssertFalse(text.contains("NAME_B"))
    }

    func testEachPanelGetsItsOwnPrompt() {
        let a = prompt(Comics.Panel(scene: "ACTION_A in a kitchen"))
        let b = prompt(Comics.Panel(scene: "ACTION_B on a beach"))
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.contains("kitchen") && b.contains("beach"))
    }

    func testHisChangeLeadsThePanel() {
        XCTAssertEqual(Comics.editedScene("SCENE_A", edit: " EDIT_A "), "EDIT_A, SCENE_A")
        XCTAssertEqual(Comics.editedScene("SCENE_A", edit: ""), "SCENE_A")
        let long = (1...30).map { "SCENE_WORD\($0)" }.joined(separator: " ")
        let text = prompt(Comics.Panel(scene: Comics.editedScene(long, edit: "EDIT_A at night")))
        XCTAssertTrue(text.contains("EDIT_A at night"), text)
    }

    func testHeartedPanelFeedsFavoredWithoutNames() {
        let other = Comics.Character(name: "NAME_B", look: "LOOK_B")
        var panel = Comics.Panel(scene: "NAME_B and her at SCENE_A")
        XCTAssertNil(Comics.heartRecipe(panel, others: [other]))
        panel.hearted = true
        let recipe = Comics.heartRecipe(panel, others: [other])
        XCTAssertEqual(recipe?.seed, 0)
        XCTAssertFalse(recipe?.prompt.contains("NAME_B") ?? true)
        XCTAssertTrue(recipe?.prompt.contains("SCENE_A") ?? false)
        // Old comics (no heart field) still read.
        let old = #"{"id":"\#(UUID().uuidString)","scene":"SCENE_A","framing":"waistUp","speaker":"","dialogue":"","caption":""}"#
        let decoded = try? JSONDecoder().decode(Comics.Panel.self, from: Data(old.utf8))
        XCTAssertEqual(decoded?.isHearted, false)
    }
}

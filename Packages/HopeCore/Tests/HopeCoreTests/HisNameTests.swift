import XCTest
@testable import HopeCore

/// His name never reaches the image model as a bare word (it was drawn as an object). Placeholder text only.
final class HisNameTests: XCTestCase {
    private let name = ImagePrompt.hisName

    func testNameBecomesTheMan() {
        XCTAssertEqual(ImagePrompt.withoutHisName("NAME_A beside \(name) at PLACE_A"), "NAME_A beside the man at PLACE_A")
        XCTAssertEqual(ImagePrompt.withoutHisName("holding \(name)'s hand"), "holding the man's hand")
        XCTAssertEqual(ImagePrompt.withoutHisName("SCENE_A"), "SCENE_A")
    }

    func testNoPromptCarriesHisName() {
        guard case .ok(let prompt, _) = ImagePrompt.build(appearance: "LOOK_A", scene: "SCENE_A with \(name)") else {
            return XCTFail("refused")
        }
        XCTAssertFalse(prompt.lowercased().contains(name.lowercased()), prompt)
        guard case .ok(let chat, _) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: "SCENE_A, \(name) beside her", request: "send me a pic", enabled: true
        ) else { return XCTFail("refused") }
        XCTAssertFalse(chat.lowercased().contains(name.lowercased()), chat)
    }

    func testComicPanelNamingHimDrawsAnAdultMan() {
        let panel = Comics.Panel(scene: "NAME_A and \(name) at PLACE_A", framing: .waistUp)
        let row = DirectorSheet.panelRow(panel, others: [], herName: "NAME_A", hisLook: "HIS_A")
        XCTAssertEqual(row.people.map(\.gender), [.woman, .man])
        XCTAssertEqual(row.people.last?.look, "HIS_A")
        let prompt = DirectorSheet.prompt(ImagePrompt.withoutHisName(row), illustrated: true, trigger: "NAME_T", style: "STYLE_A")
        XCTAssertFalse(prompt.lowercased().contains(name.lowercased()), prompt)
        guard case .ok(let built, _) = ImagePrompt.build(appearance: "LOOK_A", scene: panel.scene, illustrated: true,
                                                         sceneFirst: true, director: row, trigger: "NAME_T") else {
            return XCTFail("refused")
        }
        XCTAssertFalse(built.lowercased().contains(name.lowercased()), built)
        let alone = DirectorSheet.panelRow(Comics.Panel(scene: "NAME_A at PLACE_A"), others: [], herName: "NAME_A")
        XCTAssertEqual(alone.people.count, 1)
    }
}

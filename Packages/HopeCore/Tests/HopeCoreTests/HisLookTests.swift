import XCTest
@testable import HopeCore

final class HisLookTests: XCTestCase {
    func testEmptyLookUsesTheDefaultTone() {
        XCTAssertEqual(HisLook.effective(""), "white man")
        XCTAssertEqual(HisLook.effective("  "), "white man")
    }

    func testLookWithoutAToneGetsTheDefaultTone() {
        XCTAssertEqual(HisLook.effective("HIS_A, HIS_B"), "white man, HIS_A, HIS_B")
    }

    func testTypedToneLeadsAndIsKept() {
        XCTAssertEqual(HisLook.effective("HIS_A, fair skin"), "fair skin, HIS_A")
        XCTAssertEqual(HisLook.toneTag("fair skin, HIS_A"), "fair skin")
        XCTAssertNil(HisLook.toneTag("HIS_A, brown hair, dark hair"))
    }

    func testLightToneAddsTheDarkSkinNegative() {
        XCTAssertEqual(HisLook.negativeTerms("white man, HIS_A"), HisLook.negativeDarkTerms)
        XCTAssertEqual(HisLook.negativeTerms("HIS_A"), [])
    }

    func testCouplePhotoAlwaysCarriesHisToneAndNegative() {
        for illustrated in [true, false] {
            guard case .ok(let prompt, let negative) = ChatPhotoRecipe.outcome(
                appearance: "LOOK_A", scene: "on the couch", request: "you and me", enabled: true,
                illustrated: illustrated, trigger: "NAME_A", hisLook: ""
            ) else { return XCTFail("refused") }
            XCTAssertTrue(prompt.contains("white man"), prompt)
            XCTAssertEqual(prompt.components(separatedBy: "white man").count, 2, "his tone once: \(prompt)")
            XCTAssertTrue(negative.contains("dark-skinned male"), negative)
            XCTAssertTrue(negative.contains("black man"), negative)
            XCTAssertTrue(negative.hasPrefix("child"), "minor terms stay first: \(negative)")
            XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)
            XCTAssertLessThanOrEqual(ImagePrompt.clipCount(negative), ImagePrompt.clipBudget)
        }
    }

    func testHerAlonePhotoHasNoManWords() {
        guard case .ok(let prompt, let negative) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: "SCENE_A", request: "send me a pic", enabled: true, hisLook: ""
        ) else { return XCTFail("refused") }
        XCTAssertFalse(prompt.contains("white man"), prompt)
        XCTAssertFalse(negative.contains("black man"), negative)
    }

    func testComicPanelWithHimKeepsHisToneInTheOpening() {
        let panel = Comics.Panel(scene: "NAME_A and \(ImagePrompt.hisName) at PLACE_A", framing: .waistUp)
        let row = DirectorSheet.panelRow(panel, others: [], herName: "NAME_A", hisLook: "")
        let opening = DirectorSheet.castTags(row, illustrated: true, trigger: "NAME_T")
        XCTAssertTrue(opening.contains("white man"), "\(opening)")
        XCTAssertTrue(DirectorSheet.negativeTerms(row).contains("dark-skinned male"))
    }

    func testOldSavedRowsStillDecode() throws {
        let json = #"{"gender":"man","isHer":false,"look":"HIS_A","side":"right","depth":"same"}"#
        let person = try JSONDecoder().decode(DirectorRow.Person.self, from: Data(json.utf8))
        XCTAssertNil(person.isHim)
    }
}

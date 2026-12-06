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
}

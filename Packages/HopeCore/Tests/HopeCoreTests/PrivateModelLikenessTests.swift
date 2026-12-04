import XCTest
@testable import HopeCore

/// His GitHub model is whatever release is marked Latest; Settings says whether it carries her
/// training and asks before leaving her character model for one that doesn't. Placeholder text only.
final class PrivateModelLikenessTests: XCTestCase {
    func testHerTriggerInTheReleaseMarksItAsHers() {
        XCTAssertTrue(PrivateModelLikeness.hasHer(tag: "TAG_A", name: nil, notes: "Trigger: \(CharacterModel.trigger)."))
        XCTAssertTrue(PrivateModelLikeness.hasHer(tag: "TAG_A", name: "NAME_A \(CharacterModel.trigger.uppercased())", notes: nil))
        XCTAssertFalse(PrivateModelLikeness.hasHer(tag: "TAG_A", name: "NAME_A", notes: "NOTES_A"))
    }

    func testOnlyHerCharacterModelOrAHerReleaseCountsAsTrained() {
        XCTAssertFalse(PrivateModelLikeness.isUntrained(.character, hasHer: nil))
        XCTAssertFalse(PrivateModelLikeness.isUntrained(.privateModel, hasHer: true))
        XCTAssertTrue(PrivateModelLikeness.isUntrained(.privateModel, hasHer: false))
        XCTAssertTrue(PrivateModelLikeness.isUntrained(.privateModel, hasHer: nil))
        for kind in [ImageModelSpec.Kind.sd15, .sdxl, .wai17] {
            XCTAssertTrue(PrivateModelLikeness.isUntrained(kind, hasHer: true))
        }
    }

    func testTheCardAndDownloadSaySoUnlessTheReleaseIsHers() {
        XCTAssertNil(PrivateModelLikeness.cardWarning(hasHer: true))
        XCTAssertNotNil(PrivateModelLikeness.cardWarning(hasHer: false))
        XCTAssertNotNil(PrivateModelLikeness.cardWarning(hasHer: nil))
        XCTAssertTrue(PrivateModelLikeness.downloadNote(hasHer: true).contains("includes her training"))
        XCTAssertTrue(PrivateModelLikeness.downloadNote(hasHer: false).contains("no training of her"))
    }
}

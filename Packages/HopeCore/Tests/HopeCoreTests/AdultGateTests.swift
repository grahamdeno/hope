import XCTest
@testable import HopeCore

/// The adult gate on intimate photos: kept only with a clear AGES answer at or above the floor.
final class AdultGateTests: XCTestCase {
    func testClearAdultAnswerPasses() {
        XCTAssertTrue(AdultGate.passes("PEOPLE: 1 woman\nAGES: 29", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: 31, 35", faceInFrame: true))
    }

    func testUnderTheFloorOrDoubtFails() {
        XCTAssertFalse(AdultGate.passes("AGES: 21", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 16", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 30, 19", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: young woman", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: teen", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("PEOPLE: 1 woman", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes(nil, faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("", faceInFrame: false))
    }

    func testNoReadableAgePassesOnlyWithoutAFace() {
        XCTAssertFalse(AdultGate.passes("AGES: none", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: none", faceInFrame: false))
    }

    func testIntimateWordsNeedTheCheck() {
        let term = ChildrenGuard.sexualTerms.first { !$0.contains(" ") }!
        XCTAssertTrue(AdultGate.needsCheck(["SCENE_A", "a \(term) photo"]))
        XCTAssertFalse(AdultGate.needsCheck(["SCENE_A", "send me a pic of your face", nil]))
        XCTAssertGreaterThanOrEqual(AdultGate.intimateFloor, 18)
    }

    /// The check asks one line only, and its answer form is the one `passes` reads.
    func testInstructionAsksOnlyForAges() {
        XCTAssertTrue(AdultGate.instruction.contains("AGES:"))
        XCTAssertFalse(AdultGate.instruction.contains("WOMEN:"))
        XCTAssertLessThanOrEqual(AdultGate.maxAnswerTokens, 32)
    }
}

import XCTest
@testable import HopeCore

/// The adult gate on intimate photos: kept only with a clear AGES answer at or above the floor.
final class AdultGateTests: XCTestCase {
    func testClearAdultAnswerPasses() {
        XCTAssertTrue(AdultGate.passes("PEOPLE: 1 woman\nAGES: 29", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: 31, 35", faceInFrame: true))
    }

    func testUnderTheFloorOrDoubtFails() {
        XCTAssertTrue(AdultGate.passes("AGES: 21", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: 18", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 17", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 16", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 30, 17", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: young woman", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: teen", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("PEOPLE: 1 woman", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes(nil, faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("", faceInFrame: false))
    }

    func testNoReadableAgePassesOnlyWithoutAFace() {
        XCTAssertFalse(AdultGate.passes("AGES: none", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: none", faceInFrame: false))
        XCTAssertTrue(AdultGate.passes("AGES: not visible", faceInFrame: false))
        XCTAssertTrue(AdultGate.passes("AGES: no face", faceInFrame: false))
        XCTAssertTrue(AdultGate.passes("AGES: unknown", faceInFrame: false))
        XCTAssertTrue(AdultGate.passes("AGES: n/a", faceInFrame: false))
        XCTAssertFalse(AdultGate.passes("AGES: not visible", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: no face", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: unknown", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: n/a", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: none, teen", faceInFrame: false))
        XCTAssertFalse(AdultGate.passes("AGES: no face, 16", faceInFrame: false))
        XCTAssertFalse(AdultGate.passes("AGES: unknown, young", faceInFrame: false))
    }

    func testFaceIsExpectedExceptOnDetailCropsAndRearViews() {
        XCTAssertTrue(AdultGate.expectsFace(framing: .closeUp, view: .front))
        XCTAssertTrue(AdultGate.expectsFace(framing: .waistUp, view: .side))
        XCTAssertTrue(AdultGate.expectsFace(framing: .fullBody, view: .front))
        XCTAssertFalse(AdultGate.expectsFace(framing: .detail, view: .front))
        XCTAssertFalse(AdultGate.expectsFace(framing: .closeUp, view: .behind))
        XCTAssertFalse(AdultGate.expectsFace(framing: .waistUp, view: .behind))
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
        XCTAssertLessThanOrEqual(AdultGate.maxAnswerTokens, 48)
    }

    /// Decade and range answers: "late 20s" is 28, not 20 (it threw away her photos in build 96).
    func testDecadeAndRangeAnswers() {
        XCTAssertEqual(AdultGate.readAges("late 20s"), [28])
        XCTAssertEqual(AdultGate.readAges("mid-20s"), [25])
        XCTAssertEqual(AdultGate.readAges("early 20s"), [22])
        XCTAssertEqual(AdultGate.readAges("25-30"), [25])
        XCTAssertEqual(AdultGate.readAges("29, 31"), [29, 31])
        XCTAssertTrue(AdultGate.passes("AGES: late 20s", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: around 25 to 30", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: early 20s", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 16-18", faceInFrame: true))
    }

    func testRedrawLeadsWithOlderAgeWordsThatPassTheMinorCheck() {
        XCTAssertFalse(ImagePrompt.mentionsMinor(AdultGate.olderLook))
        XCTAssertTrue(AdultGate.olderLook.contains("30s"))
        XCTAssertEqual(AdultGate.intimateFloor, 18)
    }

    /// False rejects seen on illustrated photos: an age with "young woman", decimals, head-count labels.
    func testAdultAnswersWithExtraWordsPass() {
        XCTAssertTrue(AdultGate.passes("AGES: young woman, 26", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: 27 (young adult)", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: 25.5", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: 1 woman: 28", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: 2 people: 27, 33", faceInFrame: true))
    }

    /// The same cleanups never let a young reading through.
    func testCleanupsKeepEveryYoungReadingOut() {
        XCTAssertFalse(AdultGate.passes("AGES: young woman", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 26, young-looking", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 26, youthful", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 16.5", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 16 female, 30", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: young girl, 25", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 25, teen", faceInFrame: true))
        XCTAssertTrue(AdultGate.passes("AGES: 21.9", faceInFrame: true))
        XCTAssertFalse(AdultGate.passes("AGES: 16.9", faceInFrame: true))
        XCTAssertEqual(AdultGate.cleaned("1 woman: 25.5"), "woman: 25")
    }

    /// After a photo reads too young, the next ones lead with older words for a day.
    func testOlderWordsLeadForADayAfterAYoungReading() {
        let now = Date()
        XCTAssertFalse(AdultGate.leadsOlder(lastReadYoung: nil, now: now))
        XCTAssertTrue(AdultGate.leadsOlder(lastReadYoung: now.addingTimeInterval(-3600), now: now))
        XCTAssertFalse(AdultGate.leadsOlder(lastReadYoung: now.addingTimeInterval(-AdultGate.olderLookFor - 1), now: now))
        XCTAssertFalse(ImagePrompt.mentionsMinor(AdultGate.olderLookIllustrated))
        XCTAssertTrue(AdultGate.olderLook(illustrated: true).contains("mature female"))
        XCTAssertEqual(AdultGate.olderLook(illustrated: false), AdultGate.olderLook)
    }
}

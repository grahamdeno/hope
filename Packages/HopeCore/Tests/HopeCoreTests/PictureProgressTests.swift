import XCTest
@testable import HopeCore

/// His report: he couldn't tell a slow picture from a stuck one (build 16).
final class PictureProgressTests: XCTestCase {
    func testStepsAndText() {
        XCTAssertEqual(PictureProgress.step(fraction: 7.0 / 24.0, of: 24), 7)
        XCTAssertEqual(PictureProgress.step(fraction: 0, of: 24), 1)
        XCTAssertEqual(PictureProgress.step(fraction: 2, of: 24), 24)
        XCTAssertEqual(PictureProgress.text(.drawing(step: 7, of: 24), elapsed: 30, firstLoad: false), "Drawing 7/24")
        XCTAssertEqual(PictureProgress.text(.loading, elapsed: 80, firstLoad: false), "Loading picture model… 1:20")
        XCTAssertTrue(PictureProgress.text(.loading, elapsed: 5, firstLoad: true).contains("first time"))
        XCTAssertTrue(PictureProgress.text(.waiting("WHAT_A"), elapsed: 5, firstLoad: false).hasPrefix("Waiting for WHAT_A"))
    }

    func testStuckIsCalledOut() {
        let now = Date()
        XCTAssertNil(PictureProgress.stalled(.loading, since: now.addingTimeInterval(-600), firstLoad: true, now: now))
        XCTAssertNotNil(PictureProgress.stalled(.loading, since: now.addingTimeInterval(-600), firstLoad: false, now: now))
        XCTAssertNil(PictureProgress.stalled(.drawing(step: 3, of: 24), since: now.addingTimeInterval(-60), firstLoad: false, now: now))
        let reason = PictureProgress.stalled(.drawing(step: 3, of: 24), since: now.addingTimeInterval(-200), firstLoad: false, now: now)
        XCTAssertEqual(reason, "step 3 of 24 took over 3 minutes")
        XCTAssertNotNil(PictureProgress.stalled(.waiting("WHAT_A"), since: now.addingTimeInterval(-301), firstLoad: false, now: now))
        // Waiting on something else is called stuck after about three minutes (build 22).
        XCTAssertNil(PictureProgress.stalled(.waiting("WHAT_A"), since: now.addingTimeInterval(-170), firstLoad: false, now: now))
        XCTAssertEqual(PictureProgress.stalled(.waiting("WHAT_A"), since: now.addingTimeInterval(-181), firstLoad: false, now: now),
                       "it waited over 3 minutes for WHAT_A")
    }
}

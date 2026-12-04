import XCTest
@testable import HopeCore

final class HeatPacingTests: XCTestCase {
    func testWaitsOnlyWhenSeriouslyHotOrWorse() {
        XCTAssertFalse(HeatPacing.shouldWait(.nominal))
        XCTAssertFalse(HeatPacing.shouldWait(.fair))
        XCTAssertTrue(HeatPacing.shouldWait(.serious))
        XCTAssertTrue(HeatPacing.shouldWait(.critical))
    }

    func testNeverWaitsPastTheLimit() {
        XCTAssertTrue(HeatPacing.keepWaiting(.critical, waited: 60))
        XCTAssertFalse(HeatPacing.keepWaiting(.critical, waited: HeatPacing.maxWait))
        XCTAssertFalse(HeatPacing.keepWaiting(.fair, waited: 0))
    }

    func testCoolingIsNotCalledStuckBeforeTheWaitEnds() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertNil(PictureProgress.stalled(.cooling, since: start, firstLoad: false, now: start.addingTimeInterval(HeatPacing.maxWait)))
        XCTAssertNotNil(PictureProgress.stalled(.cooling, since: start, firstLoad: false, now: start.addingTimeInterval(HeatPacing.maxWait + 120)))
    }

    func testCoolingNeverBlamesThePhotoModel() {
        XCTAssertFalse(PictureStall.blamesModel(.cooling))
        XCTAssertTrue(PictureProgress.text(.cooling, elapsed: 65, firstLoad: false).hasPrefix("Waiting for the phone to cool down"))
    }
}

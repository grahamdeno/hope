import XCTest
@testable import HopeCore

final class DiscreetAutoTests: XCTestCase {
    private let off = DiscreetAuto.State(isOn: false, byAway: false)
    private let manual = DiscreetAuto.State(isOn: true, byAway: false)
    private let auto = DiscreetAuto.State(isOn: true, byAway: true)

    func testNoAutoLeavesItAlone() {
        XCTAssertEqual(DiscreetAuto.leaving(off, everyOpen: false, awayRule: false), off)
    }

    func testEveryOpenTurnsOnAsHopeLeaves() {
        XCTAssertEqual(DiscreetAuto.leaving(off, everyOpen: true, awayRule: true), manual)
    }

    func testAwayRuleTurnsOnAndMarksItself() {
        XCTAssertEqual(DiscreetAuto.leaving(off, everyOpen: false, awayRule: true), auto)
    }

    func testAlreadyOnByHandStaysHisChoice() {
        XCTAssertEqual(DiscreetAuto.leaving(manual, everyOpen: false, awayRule: true), manual)
        XCTAssertEqual(DiscreetAuto.check(manual, awayRule: true, awayNow: false, heldOff: false), manual)
    }

    func testAtHomeTurnsTheRuleOff() {
        XCTAssertEqual(DiscreetAuto.check(auto, awayRule: true, awayNow: false, heldOff: false), off)
    }

    func testAwayOrUnknownStaysHidden() {
        XCTAssertEqual(DiscreetAuto.check(auto, awayRule: true, awayNow: true, heldOff: false), auto)
        XCTAssertEqual(DiscreetAuto.check(auto, awayRule: true, awayNow: nil, heldOff: false), auto)
    }

    func testWalkingOutTheDoorFrosts() {
        XCTAssertEqual(DiscreetAuto.check(off, awayRule: true, awayNow: true, heldOff: false), auto)
    }

    func testHisOffTapHoldsUntilHopeLeaves() {
        XCTAssertEqual(DiscreetAuto.check(off, awayRule: true, awayNow: true, heldOff: true), off)
    }

    func testRuleOffChangesNothing() {
        XCTAssertEqual(DiscreetAuto.check(off, awayRule: false, awayNow: true, heldOff: false), off)
        XCTAssertEqual(DiscreetAuto.check(auto, awayRule: false, awayNow: false, heldOff: false), auto)
    }

    func testHomeRadius() {
        XCTAssertFalse(DiscreetAuto.isAway(distanceFromHome: 120))
        XCTAssertTrue(DiscreetAuto.isAway(distanceFromHome: 200))
    }
}

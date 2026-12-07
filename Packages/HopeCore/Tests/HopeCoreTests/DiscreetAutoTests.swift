import XCTest
@testable import HopeCore

final class DiscreetAutoTests: XCTestCase {
    private let off = DiscreetAuto.State(isOn: false, byAway: false)

    func testNoAutoLeavesItAlone() {
        XCTAssertEqual(DiscreetAuto.leaving(off, everyOpen: false, awayFromHome: false), off)
    }

    func testEveryOpenTurnsOnAsHopeLeaves() {
        XCTAssertEqual(DiscreetAuto.leaving(off, everyOpen: true, awayFromHome: true), .init(isOn: true, byAway: false))
    }

    func testAwayTurnsOnAndMarksItself() {
        XCTAssertEqual(DiscreetAuto.leaving(off, everyOpen: false, awayFromHome: true), .init(isOn: true, byAway: true))
    }

    func testAlreadyOnByHandStaysHisChoice() {
        let manual = DiscreetAuto.State(isOn: true, byAway: false)
        XCTAssertEqual(DiscreetAuto.leaving(manual, everyOpen: false, awayFromHome: true), manual)
        XCTAssertEqual(DiscreetAuto.back(manual, awayNow: false), manual)
    }

    func testBackAtHomeTurnsAwayOff() {
        let auto = DiscreetAuto.State(isOn: true, byAway: true)
        XCTAssertEqual(DiscreetAuto.back(auto, awayNow: false), off)
    }

    func testBackAwayOrUnknownStaysHidden() {
        let auto = DiscreetAuto.State(isOn: true, byAway: true)
        XCTAssertEqual(DiscreetAuto.back(auto, awayNow: true), .init(isOn: true, byAway: false))
        XCTAssertEqual(DiscreetAuto.back(auto, awayNow: nil), .init(isOn: true, byAway: false))
    }
}

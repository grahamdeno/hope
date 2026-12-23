import XCTest
@testable import HopeCore

final class LoadHistoryTests: XCTestCase {
    func testKeepsRecentRealLoads() {
        var list: [Double] = []
        for s in [5.0, 300, 320, 340, 360, 380, 400] { list = LoadHistory.adding(s, to: list) }
        XCTAssertEqual(list, [320, 340, 360, 380, 400])
    }

    func testTypicalIsTheMiddle() {
        XCTAssertNil(LoadHistory.typical([300]))
        XCTAssertEqual(LoadHistory.typical([300, 400]), 350)
        XCTAssertEqual(LoadHistory.typical([500, 300, 360]), 360)
    }

    func testLine() {
        XCTAssertEqual(LoadHistory.line(typical: nil, elapsed: 10), "This can take a few minutes")
        XCTAssertEqual(LoadHistory.line(typical: 360, elapsed: 60), "Usually about 6 min")
        XCTAssertEqual(LoadHistory.line(typical: 360, elapsed: 600), "Taking longer than usual")
    }

    func testClockRunsAcrossStages() {
        let card = ChatWait.card(.reading, elapsed: 10, totalElapsed: 400)
        XCTAssertEqual(card?.detail, ChatWait.clock(400))
    }
}

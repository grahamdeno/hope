import XCTest
@testable import HopeCore

final class FoundPlaybackTests: XCTestCase {
    private let ids = (0..<6).map { _ in UUID() }

    func testShuffleStartsWithTappedAndPlaysEveryItemOnce() {
        let order = FoundPlayback.order(ids, start: ids[3], mode: .shuffle)
        XCTAssertEqual(order.first, ids[3])
        XCTAssertEqual(order.count, ids.count)
        XCTAssertEqual(Set(order), Set(ids))
    }

    func testShuffleWithoutStartStillPlaysEveryItemOnce() {
        let order = FoundPlayback.order(ids, start: nil, mode: .shuffle)
        XCTAssertEqual(Set(order), Set(ids))
        XCTAssertEqual(order.count, ids.count)
    }

    func testInOrderPlaysFromStartToEnd() {
        XCTAssertEqual(FoundPlayback.order(ids, start: ids[2], mode: .inOrder), Array(ids[2...]))
        XCTAssertEqual(FoundPlayback.order(ids, start: nil, mode: .inOrder), ids)
    }

    func testBrowseKeepsTheList() {
        XCTAssertEqual(FoundPlayback.order(ids, start: ids[4], mode: .browse), ids)
    }

    func testGIFSecondsHasAFloor() {
        XCTAssertEqual(FoundPlayback.gifSeconds(duration: 0.8), FoundPlayback.gifMinimumSeconds)
        XCTAssertEqual(FoundPlayback.gifSeconds(duration: 7.5), 7.5)
        XCTAssertEqual(FoundPlayback.gifSeconds(duration: .nan), FoundPlayback.gifMinimumSeconds)
    }
}

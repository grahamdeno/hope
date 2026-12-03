import XCTest
@testable import HopeCore

final class MediaStripTests: XCTestCase {
    func testIndexStaysInsideTheGallery() {
        XCTAssertEqual(MediaStrip.clamped(0, count: 0), 0)
        XCTAssertEqual(MediaStrip.clamped(-3, count: 4), 0)
        XCTAssertEqual(MediaStrip.clamped(2, count: 4), 2)
        XCTAssertEqual(MediaStrip.clamped(9, count: 4), 3)
    }

    func testOnlyTheNeighborsStayLoaded() {
        XCTAssertEqual(MediaStrip.resident(0, count: 0), [])
        XCTAssertEqual(MediaStrip.resident(0, count: 5), [0, 1])
        XCTAssertEqual(MediaStrip.resident(2, count: 5), [1, 2, 3])
        XCTAssertEqual(MediaStrip.resident(4, count: 5), [3, 4])
        XCTAssertEqual(MediaStrip.resident(99, count: 5), [3, 4])
    }

    func testRemovingAnItemShowsTheNextOrCloses() {
        XCTAssertNil(MediaStrip.indexAfterRemoval(of: 0, count: 0))
        XCTAssertNil(MediaStrip.indexAfterRemoval(of: 0, count: 1))
        XCTAssertEqual(MediaStrip.indexAfterRemoval(of: 0, count: 4), 0) // the next item slides into this place
        XCTAssertEqual(MediaStrip.indexAfterRemoval(of: 2, count: 4), 2)
        XCTAssertEqual(MediaStrip.indexAfterRemoval(of: 3, count: 4), 2) // the last one: land on the new last
        XCTAssertEqual(MediaStrip.indexAfterRemoval(of: -1, count: 4), 0)
    }

    func testIndexLabel() {
        XCTAssertEqual(MediaStrip.label(index: 0, count: 0), "")
        XCTAssertEqual(MediaStrip.label(index: 0, count: 12), "1 of 12")
        XCTAssertEqual(MediaStrip.label(index: 2, count: 12), "3 of 12")
        XCTAssertEqual(MediaStrip.label(index: 40, count: 12), "12 of 12")
    }

    func testASidewaysDragTurnsThePageAndASeekOrZoomDoesNot() {
        XCTAssertTrue(MediaStrip.turnsPage(dx: -40, dy: 8, zoomed: false))
        XCTAssertTrue(MediaStrip.turnsPage(dx: 30, dy: 10, zoomed: false))
        XCTAssertFalse(MediaStrip.turnsPage(dx: -10, dy: 2, zoomed: false)) // inside the slop
        XCTAssertFalse(MediaStrip.turnsPage(dx: 12, dy: 40, zoomed: false)) // downward, so it closes or is ignored
        XCTAssertFalse(MediaStrip.turnsPage(dx: -40, dy: 8, zoomed: true))
        XCTAssertFalse(MediaStrip.turnsPage(dx: .nan, dy: 0, zoomed: false))
    }

    func testStepFollowsTheFinger() {
        XCTAssertEqual(MediaStrip.step(dx: -80, width: 200), 1)
        XCTAssertEqual(MediaStrip.step(dx: 80, width: 200), -1)
        XCTAssertEqual(MediaStrip.step(dx: 10, width: 200), 0)
        XCTAssertEqual(MediaStrip.step(dx: -80, width: 0), 0)
        XCTAssertEqual(MediaStrip.step(dx: .nan, width: 200), 0)
    }
}

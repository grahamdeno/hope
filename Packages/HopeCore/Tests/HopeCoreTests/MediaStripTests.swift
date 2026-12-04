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

    func testIndexLabel() {
        XCTAssertEqual(MediaStrip.label(index: 0, count: 0), "")
        XCTAssertEqual(MediaStrip.label(index: 0, count: 12), "1 of 12")
        XCTAssertEqual(MediaStrip.label(index: 2, count: 12), "3 of 12")
        XCTAssertEqual(MediaStrip.label(index: 40, count: 12), "12 of 12")
    }

    func testDeletingThePhotoOnScreenShowsTheNextOne() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(MediaStrip.indexAfterRemoval(previous: ids, showing: 1, next: ["a", "c"]), 1)
        XCTAssertEqual(MediaStrip.indexAfterRemoval(previous: ids, showing: 0, next: ["b", "c"]), 0)
        XCTAssertEqual(MediaStrip.indexAfterRemoval(previous: ids, showing: 2, next: ["a", "b"]), 1)
        XCTAssertNil(MediaStrip.indexAfterRemoval(previous: ["a"], showing: 0, next: [String]()))
    }

    func testDeletingAnotherPhotoStaysOnTheSameOne() {
        XCTAssertEqual(MediaStrip.indexAfterRemoval(previous: ["a", "b", "c"], showing: 2, next: ["b", "c"]), 1)
        XCTAssertEqual(MediaStrip.indexAfterRemoval(previous: ["a", "b", "c"], showing: 0, next: ["a", "b"]), 0)
    }

    func testUndoShowsThePhotoThatCameBack() {
        XCTAssertEqual(MediaStrip.indexAfterRemoval(previous: ["a", "c"], showing: 1, next: ["a", "b", "c"], prefer: "b"), 1)
        // Still gone: stay with the photo that took its place.
        XCTAssertEqual(MediaStrip.indexAfterRemoval(previous: ["a", "b", "c"], showing: 1, next: ["a", "c"], prefer: "b"), 1)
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

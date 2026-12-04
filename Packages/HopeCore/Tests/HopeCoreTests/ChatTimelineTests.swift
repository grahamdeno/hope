import XCTest
@testable import HopeCore

final class ChatTimelineTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testTimeLineGoesFirstAndAfterAQuietHour() {
        let dates = [start, start + 60, start + 60 + 3599, start + 60 + 3599 + 3600]
        XCTAssertEqual(ChatTimeline.stamped(dates), [0, 3])
        XCTAssertEqual(ChatTimeline.stamped([]), [])
    }

    func testTailOnLastBubbleOfEachRun() {
        let him = ChatTimeline.Row(fromHim: true, isText: true)
        let her = ChatTimeline.Row(fromHim: false, isText: true)
        let photo = ChatTimeline.Row(fromHim: false, isText: false)
        let rows = [him, him, her, her, photo, her]
        XCTAssertEqual(ChatTimeline.tailed(rows, stamped: []), [1, 3, 5])
        // A time line splits a run.
        XCTAssertEqual(ChatTimeline.tailed([him, him], stamped: [1]), [0, 1])
    }

    func testSmallGapWhereTheSenderChanges() {
        let him = ChatTimeline.Row(fromHim: true, isText: true)
        let her = ChatTimeline.Row(fromHim: false, isText: true)
        let photo = ChatTimeline.Row(fromHim: false, isText: false)
        XCTAssertEqual(ChatTimeline.turns([him, him, her, photo, him]), [2, 4])
        XCTAssertEqual(ChatTimeline.turns([]), [])
        XCTAssertEqual(ChatTimeline.turns([her]), [])
    }
}

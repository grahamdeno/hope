import XCTest
@testable import HopeCore

final class JobBoardTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID()

    private func board() -> JobBoard {
        var board = JobBoard()
        board.add(.init(id: a, kind: .comic, title: "TITLE_A"))
        board.add(.init(id: b, kind: .caption, title: "TITLE_B"))
        board.add(.init(id: c, kind: .download, title: "TITLE_C"))
        return board
    }

    func testRunningStaysOnTopAndHisOrderSetsWhatGoesNext() {
        var board = board()
        board.start(b)
        XCTAssertEqual(board.queue.map(\.id), [b, a, c])
        board.reorder([c, b, a])
        XCTAssertEqual(board.queue.map(\.id), [b, c, a], "the running job stays on top")
        board.yield(b)
        board.setWaiting(a, true)
        board.setWaiting(c, true)
        XCTAssertTrue(board.mayGo(c))
        XCTAssertFalse(board.mayGo(a), "c is ahead of a in his order")
        board.pause(c)
        XCTAssertFalse(board.mayGo(c))
        XCTAssertTrue(board.mayGo(a), "a paused job doesn't hold the others up")
        board.resume(c)
        XCTAssertTrue(board.mayGo(c))
        XCTAssertTrue(board.mayGo(UUID()), "jobs not on the board are never held")
    }

    func testFinishedJobsGoToHistoryWithTheirReason() {
        var board = board()
        board.finish(a, .failed, reason: "REASON_A")
        board.finish(b, .cancelled)
        board.finish(c, .done)
        XCTAssertTrue(board.queue.isEmpty)
        XCTAssertEqual(board.history.map(\.id), [c, b, a])
        XCTAssertEqual(board.history.last?.reason, "REASON_A")
        board.add(.init(id: a, kind: .comic, title: "TITLE_A"))
        XCTAssertEqual(board.history.map(\.id), [c, b], "Retry brings it back")
        XCTAssertEqual(board.queue.map(\.id), [a])
    }

    func testCapsuleMatchesTheQueueAndIgnoresHistory() {
        var board = JobBoard()
        XCTAssertNil(board.capsuleLine)
        let photo = UUID(), other = UUID()
        board.add(.init(id: photo, kind: .chatPhoto, title: "Her photo in the chat"))
        XCTAssertEqual(board.capsuleLine, "1 job waiting")
        board.start(photo)
        XCTAssertEqual(board.capsuleLine, "1 job running")
        board.add(.init(id: other, kind: .download, title: "Download"))
        XCTAssertEqual(board.capsuleLine, "1 running · 1 waiting")
        board.finish(photo, .cancelled, reason: "stopped")
        board.finish(other, .failed, reason: "closed")
        XCTAssertNil(board.capsuleLine, "a cancelled or failed job is history, not a waiting job")
        XCTAssertEqual(board.history.count, 2)
    }

    func testQueueSurvivesARelaunch() {
        var board = board()
        board.start(a)
        board.pause(c)
        board.update(a, detail: "DETAIL_A", progress: 0.4)
        var restored = JobBoard.decode(board.encoded())
        XCTAssertEqual(restored, board)
        restored.relaunched()
        XCTAssertEqual(restored.queue.map(\.status), [.queued, .queued, .paused])
        XCTAssertEqual(restored.queue.first?.progress, 0.4)
        XCTAssertEqual(JobBoard.decode(Data("junk".utf8)), JobBoard())
    }
}

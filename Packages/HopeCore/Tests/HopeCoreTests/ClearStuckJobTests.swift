import XCTest
@testable import HopeCore

final class ClearStuckJobTests: XCTestCase {
    private func board(_ ids: [UUID]) -> JobBoard {
        var b = JobBoard()
        for id in ids { b.add(.init(id: id, kind: .comic, title: "x")) }
        return b
    }

    func testClearAllEmptiesTheQueueWhateverTheState() {
        let a = UUID(), b = UUID(), c = UUID()
        var board = board([a, b, c])
        board.start(a)
        board.pause(b)
        board.setWaiting(c, true)
        let ids = board.clearAll(reason: "cleared")
        XCTAssertEqual(Set(ids), [a, b, c])
        XCTAssertTrue(board.queue.isEmpty)
        XCTAssertEqual(board.history.count, 3)
        XCTAssertTrue(board.history.allSatisfy { $0.status == .cancelled && $0.reason == "cleared" })
    }

    func testLaunchSweepDropsEverythingNotLive() {
        let stale = UUID(), live = UUID()
        var board = board([stale, live])
        let dropped = board.sweep(keeping: [live], reason: "closed")
        XCTAssertEqual(dropped, [stale])
        XCTAssertEqual(board.queue.map(\.id), [live])
        XCTAssertEqual(board.history.first?.status, .failed)
        var fresh = self.board([stale, live])
        fresh.sweep(keeping: [], reason: "closed")
        XCTAssertTrue(fresh.queue.isEmpty)
    }

    func testAStaleWaitingEntryNeverHoldsAnyoneUp() {
        let ghost = UUID(), mine = UUID()
        var board = board([ghost, mine])
        board.setWaiting(ghost, true)
        XCTAssertFalse(board.mayGo(mine), "old behavior: a waiting entry ahead blocks")
        XCTAssertTrue(board.mayGo(mine, live: [mine]), "a ghost that isn't live does not")
        XCTAssertFalse(board.mayGo(mine, live: [ghost, mine]), "a live waiting job still goes first")
    }

    func testCancelledEntryIsGoneFromTheCount() {
        let a = UUID()
        var board = board([a])
        board.finish(a, .cancelled, reason: "You cancelled it.")
        XCTAssertEqual(board.queue.count, 0)
    }
}

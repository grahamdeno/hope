import XCTest
@testable import HopeCore

final class PictureEngineHolderTests: XCTestCase {
    func testFreeWhenNothingHoldsIt() {
        XCTAssertEqual(PictureEngineWait.kind(holder: nil, me: UUID(), live: []), .free)
        XCTAssertNil(PictureEngineWait.what(.free))
    }

    func testARetryNamesItsOwnLastTry() {
        let photo = UUID()
        let holder = PictureEngineHolder(owner: photo, label: "a chat photo")
        XCTAssertEqual(PictureEngineWait.kind(holder: holder, me: photo, live: [photo]), .ownLastTry)
        XCTAssertTrue(PictureEngineWait.what(.ownLastTry)!.contains("this photo's last try"))
    }

    func testAReleasedTryIsLettingGoSoRefreshDoesNotWaitOnIt() {
        let photo = UUID()
        let stopped = PictureEngineHolder(owner: photo, label: "a chat photo", abandoned: true)
        // Release already stopped this photo's call. A refresh must not call that its own last try.
        XCTAssertEqual(PictureEngineWait.kind(holder: stopped, me: photo, live: []), .lettingGo("a chat photo"))
        XCTAssertEqual(PictureEngineWait.next(holder: stopped, retrying: photo, slotHolder: nil), .draw(joinAbandoned: true))
        XCTAssertEqual(PictureEngineWait.next(holder: nil, retrying: photo, slotHolder: nil), .draw(joinAbandoned: false))
        let live = PictureEngineHolder(owner: photo, label: "a chat photo")
        XCTAssertEqual(PictureEngineWait.next(holder: live, retrying: photo, slotHolder: photo), .leaveRunning)
        XCTAssertEqual(PictureEngineWait.next(holder: live, retrying: photo, slotHolder: nil), .draw(joinAbandoned: false))
    }

    func testAnotherLiveJobIsNamed() {
        let comic = UUID()
        let holder = PictureEngineHolder(owner: comic, label: "a comic picture")
        let kind = PictureEngineWait.kind(holder: holder, me: UUID(), live: [comic])
        XCTAssertEqual(kind, .other("a comic picture"))
        XCTAssertEqual(PictureEngineWait.what(kind), "the picture model to finish a comic picture")
    }

    func testAHolderWithNoLiveTaskIsLettingGo() {
        let gone = UUID()
        let holder = PictureEngineHolder(owner: gone, label: "a chat photo")
        XCTAssertEqual(PictureEngineWait.kind(holder: holder, me: UUID(), live: []), .lettingGo("a chat photo"))
        let stopped = PictureEngineHolder(owner: gone, label: "a chat photo", abandoned: true)
        XCTAssertEqual(PictureEngineWait.kind(holder: stopped, me: UUID(), live: [gone]), .lettingGo("a chat photo"))
        // Work with no job (warmup, her own photos) is named as it is.
        let warm = PictureEngineHolder(owner: nil, label: "warming up the photo model")
        XCTAssertEqual(PictureEngineWait.kind(holder: warm, me: UUID(), live: []), .other("warming up the photo model"))
    }

    func testRetryLeavesALiveUninterruptibleTryAlone() {
        let photo = UUID()
        let live = PictureEngineHolder(owner: photo, label: "a chat photo")
        XCTAssertTrue(PictureEngineWait.retryKeepsRunningAttempt(holder: live, retrying: photo, slotHolder: photo))
        XCTAssertFalse(PictureEngineWait.retryKeepsRunningAttempt(holder: live, retrying: photo, slotHolder: nil))
        XCTAssertFalse(PictureEngineWait.retryKeepsRunningAttempt(holder: nil, retrying: photo, slotHolder: photo))
        let stopped = PictureEngineHolder(owner: photo, label: "a chat photo", abandoned: true)
        XCTAssertFalse(PictureEngineWait.retryKeepsRunningAttempt(holder: stopped, retrying: photo, slotHolder: photo))
    }

    func testReleaseMessage() {
        XCTAssertTrue(PictureEngineWait.releaseMessage(holder: nil).hasPrefix("The picture model is free"))
        let start = Date()
        let text = PictureEngineWait.releaseMessage(holder: PictureEngineHolder(owner: nil, label: "a chat photo", since: start),
                                                    now: start.addingTimeInterval(75))
        XCTAssertTrue(text.contains("a chat photo (1:15)"))
    }
}

import XCTest
@testable import HopeCore

final class PictureEngineHolderTests: XCTestCase {
    func testFreeWhenNothingHoldsIt() {
        XCTAssertEqual(PictureEngineWait.kind(holder: nil, me: UUID(), live: []), .free)
        XCTAssertNil(PictureEngineWait.what(.free))
    }

    func testAPhotoDoesNotWaitOnItself() {
        let photo = UUID(), other = UUID()
        let own = PictureEngineHolder(owner: photo, label: "a chat photo")
        let abandoned = PictureEngineHolder(owner: photo, label: "a chat photo", abandoned: true)
        XCTAssertEqual(PictureEngineWait.kind(holder: own, me: photo, live: [photo]), .ownWork)
        XCTAssertEqual(PictureEngineWait.kind(holder: abandoned, me: photo, live: []), .ownWork)
        XCTAssertFalse(PictureEngineWait.waits(.ownWork))
        XCTAssertFalse(PictureEngineWait.waitsOnEngine(holder: own, photo: photo))
        XCTAssertFalse(PictureEngineWait.waitsOnEngine(holder: abandoned, photo: photo))
        XCTAssertNil(PictureEngineWait.what(.ownWork))
        // Someone else's call is still a wait, so this photo is not treated as blocking that decision.
        XCTAssertTrue(PictureEngineWait.waitsOnEngine(holder: own, photo: other))
        // Asking for a different picture is accepted behind this one. This one is not cancelled for it.
        XCTAssertTrue(PictureEngineWait.queuesBehind(livePhoto: photo, asking: other))
        XCTAssertFalse(PictureEngineWait.queuesBehind(livePhoto: photo, asking: photo))
        XCTAssertFalse(PictureEngineWait.queuesBehind(livePhoto: nil, asking: other))
    }

    func testRetryDoesNotShowTheStuckLettingGoNoticeForTheCurrentPhoto() {
        let photo = UUID(), other = UUID()
        let stopped = PictureEngineHolder(owner: photo, label: "a chat photo", abandoned: true)
        XCTAssertNil(PictureEngineWait.retryLettingGoNotice(holder: stopped, photo: photo))
        XCTAssertEqual(PictureEngineWait.next(holder: stopped, retrying: photo, slotHolder: nil), .draw(joinAbandoned: false))
        XCTAssertEqual(PictureEngineWait.next(holder: stopped, retrying: photo, slotHolder: photo), .leaveRunning)
        // The line he kept seeing is the one a different stopped picture can still produce.
        let stuck = "Waiting for the picture model to let go of a chat photo that was stopped"
        let otherStopped = PictureEngineHolder(owner: other, label: "a chat photo", abandoned: true)
        let notice = PictureEngineWait.retryLettingGoNotice(holder: otherStopped, photo: photo)
        XCTAssertEqual(notice, "the picture model to let go of a chat photo that was stopped")
        let line = PictureProgress.text(.waiting(notice!), elapsed: 65, firstLoad: false)
        XCTAssertTrue(line.hasPrefix(stuck))
        XCTAssertNil(PictureEngineWait.retryLettingGoNotice(holder: stopped, photo: photo))
    }

    func testAReleasedOtherPictureIsLettingGo() {
        let photo = UUID(), other = UUID()
        let stopped = PictureEngineHolder(owner: other, label: "a chat photo", abandoned: true)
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
        // The slot is the live attempt even before the engine records a holder, and even if that
        // call was marked abandoned. Replacing it is what started the stuck notice.
        XCTAssertTrue(PictureEngineWait.retryKeepsRunningAttempt(holder: nil, retrying: photo, slotHolder: photo))
        let stopped = PictureEngineHolder(owner: photo, label: "a chat photo", abandoned: true)
        XCTAssertTrue(PictureEngineWait.retryKeepsRunningAttempt(holder: stopped, retrying: photo, slotHolder: photo))
    }

    func testReleasePictureModelLeavesTheCurrentLivePhoto() {
        let photo = UUID(), other = UUID()
        XCTAssertFalse(PictureEngineWait.releaseCancels(job: photo, livePhoto: photo))
        XCTAssertTrue(PictureEngineWait.releaseCancels(job: other, livePhoto: photo))
        XCTAssertTrue(PictureEngineWait.releaseCancels(job: photo, livePhoto: nil))
        let holder = PictureEngineHolder(owner: photo, label: "a chat photo")
        XCTAssertFalse(PictureEngineWait.releaseAbandons(holder: holder, livePhoto: photo))
        let abandoned = PictureEngineHolder(owner: photo, label: "a chat photo", abandoned: true)
        XCTAssertFalse(PictureEngineWait.releaseAbandons(holder: abandoned, livePhoto: photo))
        XCTAssertTrue(PictureEngineWait.releaseAbandons(holder: holder, livePhoto: other))
        XCTAssertTrue(PictureEngineWait.releaseAbandons(holder: PictureEngineHolder(owner: nil, label: "warming up the photo model"), livePhoto: photo))
        XCTAssertFalse(PictureEngineWait.releaseAbandons(holder: nil, livePhoto: photo))
        let start = Date()
        let spared = PictureEngineWait.releaseMessage(holder: PictureEngineHolder(owner: photo, label: "a chat photo", since: start),
                                                       sparedLivePhoto: true, now: start.addingTimeInterval(75))
        XCTAssertTrue(spared.contains("left running"))
        XCTAssertTrue(spared.contains("a chat photo (1:15)"))
        XCTAssertFalse(spared.contains("Tap Try again"))
        XCTAssertTrue(PictureEngineWait.releaseMessage(holder: nil, sparedLivePhoto: true).contains("left running"))
    }

    func testReleaseMessage() {
        XCTAssertTrue(PictureEngineWait.releaseMessage(holder: nil).hasPrefix("The picture model is free"))
        let start = Date()
        let text = PictureEngineWait.releaseMessage(holder: PictureEngineHolder(owner: nil, label: "a chat photo", since: start),
                                                    now: start.addingTimeInterval(75))
        XCTAssertTrue(text.contains("a chat photo (1:15)"))
    }

    func testARetryWaitsVisiblyOnItsEarlierTrysLoad() {
        let photo = UUID()
        let oldLoad = PictureEngineHolder(owner: photo, label: "a chat photo", abandoned: true, attempt: 3)
        // The new try (attempt 4) of the same photo: a visible wait, not a silent pass into the engine.
        XCTAssertEqual(PictureEngineWait.kind(holder: oldLoad, me: photo, attempt: 4, live: [photo]), .ownEarlierTry)
        XCTAssertTrue(PictureEngineWait.waits(.ownEarlierTry))
        XCTAssertNotNil(PictureEngineWait.what(.ownEarlierTry))
        // The same try is still its own work.
        let current = PictureEngineHolder(owner: photo, label: "a chat photo", attempt: 4)
        XCTAssertEqual(PictureEngineWait.kind(holder: current, me: photo, attempt: 4, live: [photo]), .ownWork)
        // Without attempts the old rule holds.
        XCTAssertEqual(PictureEngineWait.kind(holder: oldLoad, me: photo, live: []), .ownWork)
        XCTAssertFalse(oldLoad.isEarlierTry(of: photo, attempt: nil))
        XCTAssertFalse(oldLoad.isEarlierTry(of: UUID(), attempt: 4))
    }

    func testReleaseNeverUnloadsUnderAPictureHeAskedFor() {
        XCTAssertFalse(PictureEngineWait.releaseUnloads(livePhoto: UUID(), engineBusy: false))
        XCTAssertFalse(PictureEngineWait.releaseUnloads(livePhoto: nil, engineBusy: true))
        XCTAssertTrue(PictureEngineWait.releaseUnloads(livePhoto: nil, engineBusy: false))
    }
}

import XCTest
@testable import HopeCore

final class PictureAttemptsTests: XCTestCase {
    private let a = UUID(), b = UUID()

    // MARK: RenderSlot

    func testNewAttemptReplacesTheOldOneInsteadOfWaiting() {
        var slot = RenderSlot()
        let first = slot.acquire(a)
        XCTAssertTrue(slot.isCurrent(first))
        let second = slot.acquire(a)
        XCTAssertGreaterThan(second, first)
        XCTAssertFalse(slot.isCurrent(first), "the old attempt is stale as soon as the new one starts")
        XCTAssertTrue(slot.isCurrent(second))
        XCTAssertEqual(slot.holder, a)
    }

    func testLateFinishOfAnOldAttemptCannotFreeANewerOne() {
        var slot = RenderSlot()
        let first = slot.acquire(a)
        XCTAssertEqual(slot.forceRelease(), a)
        XCTAssertFalse(slot.isHeld)
        let second = slot.acquire(a)
        XCTAssertFalse(slot.release(first), "the stuck attempt finishing late does nothing")
        XCTAssertTrue(slot.isHeld)
        XCTAssertTrue(slot.isCurrent(second))
        XCTAssertTrue(slot.release(second))
        XCTAssertFalse(slot.isHeld)
    }

    func testEveryExitFreesTheSlotOnce() {
        var slot = RenderSlot()
        // success, error and cancellation all end the same way
        for _ in 0..<3 {
            let attempt = slot.acquire(b)
            XCTAssertTrue(slot.release(attempt))
            XCTAssertFalse(slot.release(attempt), "a second release is a no-op")
            XCTAssertFalse(slot.isHeld)
        }
    }

    func testForceReleaseOfAnEmptySlotIsHarmlessAndStillStalesOldAttempts() {
        var slot = RenderSlot()
        let attempt = slot.acquire(a)
        XCTAssertTrue(slot.release(attempt))
        XCTAssertNil(slot.forceRelease())
        XCTAssertFalse(slot.isCurrent(attempt))
    }

    func testAReleasedSlotIsNeverCurrent() {
        var slot = RenderSlot()
        let attempt = slot.acquire(a)
        slot.release(attempt)
        XCTAssertFalse(slot.isCurrent(attempt))
    }

    // MARK: AttemptCounter

    func testDelayedFinishOfAnOldAttemptIsIgnoredAfterARetry() {
        var counter = AttemptCounter()
        let first = counter.next(a)
        // the old attempt schedules "finish my job in a second" with its own number...
        let scheduled = counter.current(a)
        XCTAssertEqual(scheduled, first)
        // ...but the photo is tried again before that happens
        let second = counter.next(a)
        XCTAssertFalse(counter.isCurrent(a, scheduled))
        XCTAssertTrue(counter.isCurrent(a, second))
        XCTAssertEqual(counter.next(b), 1, "jobs count separately")
    }

    // MARK: BoundedWait

    func testWaitEndsWhenTheOtherTaskEnds() async throws {
        let other = Task<Void, Never> { _ = try? await Task.sleep(for: .milliseconds(50)) }
        let outcome = try await BoundedWait.wait(for: other, limit: 5)
        XCTAssertEqual(outcome, .finished)
    }

    func testWaitGivesUpOnATaskThatNeverEnds() async throws {
        let stuck = Task<Void, Never> {
            while !Task.isCancelled { _ = try? await Task.sleep(for: .milliseconds(20)) }
        }
        defer { stuck.cancel() }
        let started = Date()
        let outcome = try await BoundedWait.wait(for: stuck, limit: 0.2)
        XCTAssertEqual(outcome, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testWaitEndsWhenTheWaiterIsCancelled() async {
        let stuck = Task<Void, Never> {
            while !Task.isCancelled { _ = try? await Task.sleep(for: .milliseconds(20)) }
        }
        defer { stuck.cancel() }
        let waiter = Task { () -> Bool in
            do { _ = try await BoundedWait.wait(for: stuck, limit: 60); return false } catch { return error is CancellationError }
        }
        _ = try? await Task.sleep(for: .milliseconds(100))
        waiter.cancel()
        let cancelled = await waiter.value
        XCTAssertTrue(cancelled, "cancelling the waiter ends the wait at once (await task.value would not)")
    }

    func testWaitOnAFinishedTaskReturnsAtOnce() async throws {
        let done = Task<Void, Never> {}
        await done.value
        let outcome = try await BoundedWait.wait(for: done, limit: 5)
        XCTAssertEqual(outcome, .finished)
    }

    // MARK: PictureStall

    func testStallNotesAreVisibleAndOfferTryAgain() {
        XCTAssertTrue(PictureStall.note(reason: "REASON_A", switchedModel: false, isGIF: false).hasSuffix("Tap Try again."))
        XCTAssertTrue(PictureStall.note(reason: "REASON_A", switchedModel: true, isGIF: false).contains("Switched back"))
        XCTAssertTrue(PictureStall.note(reason: "REASON_A", switchedModel: false, isGIF: true).contains("Ask for it again"))
    }

    func testWaitingOnSomethingElseDoesNotBlameThePhotoModel() {
        XCTAssertFalse(PictureStall.blamesModel(.waiting("WHAT_A")))
        XCTAssertTrue(PictureStall.blamesModel(.loading))
        XCTAssertTrue(PictureStall.blamesModel(.drawing(step: 1, of: 20)))
        XCTAssertTrue(PictureStall.blamesModel(nil))
    }
}

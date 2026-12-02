import XCTest
@testable import HopeCore

final class ShapeHealthTests: XCTestCase {
    func testSquareIsAlwaysAllowed() {
        var health = ShapeHealth()
        health.stalled(.character, .square)
        XCTAssertEqual(health.state(.character, .square), .proven)
        XCTAssertEqual(health.pick(.square, explicit: false, kind: .character, available: [.square]), .square)
    }

    func testAutomaticStaysSquareUntilThePackFinishesOnePicture() {
        var health = ShapeHealth()
        let all: [ImageShape] = [.square, .portrait, .landscape]
        XCTAssertEqual(health.pick(.portrait, explicit: false, kind: .character, available: all), .square)
        health.succeeded(.character, .portrait)
        XCTAssertEqual(health.pick(.portrait, explicit: false, kind: .character, available: all), .portrait)
        // Per pack: landscape and the other kind are still untested.
        XCTAssertEqual(health.pick(.landscape, explicit: false, kind: .character, available: all), .square)
        XCTAssertEqual(health.pick(.portrait, explicit: false, kind: .wai17, available: all), .square)
    }

    func testHisOwnAskUsesAnUntestedPack() {
        let health = ShapeHealth()
        XCTAssertEqual(health.pick(.landscape, explicit: true, kind: .character, available: [.square, .landscape]), .landscape)
        XCTAssertEqual(health.pick(.landscape, explicit: true, kind: .character, available: [.square]), .square)
    }

    func testAStalledPackFallsBackToSquareUntilTryAgain() {
        var health = ShapeHealth()
        health.succeeded(.character, .portrait)
        health.stalled(.character, .portrait)
        XCTAssertEqual(health.state(.character, .portrait), .stalled)
        XCTAssertEqual(health.pick(.portrait, explicit: true, kind: .character, available: [.square, .portrait]), .square)
        health.reset(.character, .portrait)
        XCTAssertEqual(health.state(.character, .portrait), .untested)
        XCTAssertEqual(health.pick(.portrait, explicit: true, kind: .character, available: [.square, .portrait]), .portrait)
    }

    func testSavedAndReadBack() {
        var health = ShapeHealth()
        health.succeeded(.character, .portrait)
        health.stalled(.character, .landscape)
        XCTAssertEqual(ShapeHealth.decode(health.encoded()), health)
        XCTAssertEqual(ShapeHealth.decode(Data("junk".utf8)), ShapeHealth())
        XCTAssertEqual(ShapeHealth.decode(nil), ShapeHealth())
    }
}

final class DecodePhaseTests: XCTestCase {
    func testLastStepMeansDecoding() {
        XCTAssertEqual(PictureProgress.phase(fraction: 1, of: 24), .decoding)
        XCTAssertEqual(PictureProgress.phase(fraction: 0.5, of: 24), .drawing(step: 12, of: 24))
    }

    func testDecodingHasItsOwnLongerLimit() {
        XCTAssertGreaterThan(PictureProgress.limit(.decoding, firstLoad: false), PictureProgress.limit(.finishing, firstLoad: false))
        XCTAssertGreaterThanOrEqual(PictureProgress.limit(.decoding, firstLoad: true), PictureProgress.limit(.decoding, firstLoad: false))
        XCTAssertTrue(PictureProgress.text(.decoding, elapsed: 5, firstLoad: false).hasPrefix("Finishing the picture"))
        XCTAssertTrue(PictureProgress.text(.checking, elapsed: 5, firstLoad: false).hasPrefix("Checking the photo"))
        let start = Date()
        XCTAssertNil(PictureProgress.stalled(.decoding, since: start, firstLoad: false, now: start.addingTimeInterval(200)))
        XCTAssertNotNil(PictureProgress.stalled(.decoding, since: start, firstLoad: false, now: start.addingTimeInterval(500)))
    }

    func testAStallAfterTheLastStepNeverBlamesThePhotoModel() {
        XCTAssertFalse(PictureStall.blamesModel(.decoding))
        XCTAssertFalse(PictureStall.blamesModel(.finishing))
        XCTAssertFalse(PictureStall.blamesModel(.checking))
        XCTAssertFalse(PictureStall.blamesModel(.waiting("x")))
        XCTAssertTrue(PictureStall.blamesModel(.loading))
        XCTAssertTrue(PictureStall.blamesModel(.drawing(step: 3, of: 24)))
        XCTAssertTrue(PictureProgress.isAfterLastStep(.decoding))
        XCTAssertTrue(PictureProgress.isAfterLastStep(.finishing))
        XCTAssertFalse(PictureProgress.isAfterLastStep(.drawing(step: 3, of: 24)))
        XCTAssertFalse(PictureProgress.isAfterLastStep(nil))
    }
}

final class FreshLaunchQueueTests: XCTestCase {
    func testChatPicturesAreNotRestartedOnAFreshLaunch() {
        let photo = UUID(), gif = UUID(), comic = UUID()
        var queue = PendingRenders()
        queue.add(.init(messageID: photo, isGIF: false, seed: 1))
        queue.add(.init(messageID: gif, isGIF: true, seed: nil))
        queue.add(.init(messageID: comic, isGIF: false, seed: nil, work: .comic))
        let dropped = queue.dropChatPictures()
        XCTAssertEqual(Set(dropped), [photo, gif])
        XCTAssertEqual(queue.jobs.map(\.messageID), [comic])
    }
}

final class TimeLimitTests: XCTestCase {
    func testAQuickStepGivesItsValue() async {
        let value = await TimeLimit.value(limit: 5) { () async -> Int? in 7 }
        XCTAssertEqual(value, 7)
    }

    func testASlowStepIsCutOffAndCancelled() async {
        let cancelled = TimeLimit.OneValue<Bool>()
        let started = Date()
        let value = await TimeLimit.value(limit: 0.2, grace: 2) { () async -> Int? in
            do { try await Task.sleep(for: .seconds(30)) } catch { cancelled.set(true) }
            return 1
        }
        XCTAssertNil(value)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let wasCancelled = await cancelled.value()
        XCTAssertTrue(wasCancelled)
    }

    func testAStepThatIgnoresCancelIsNotWaitedOnPastTheGrace() async {
        let started = Date()
        let value = await TimeLimit.value(limit: 0.1, grace: 0.3) { () async -> Int? in
            let end = Date().addingTimeInterval(3)
            while Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
            return 1
        }
        XCTAssertNil(value)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }
}

final class SerialGateTests: XCTestCase {
    func testRunsNeverOverlap() async throws {
        let gate = SerialGate()
        let counter = Overlap()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await gate.run {
                        await counter.enter()
                        try await Task.sleep(for: .milliseconds(30))
                        await counter.leave()
                    }
                }
            }
            try await group.waitForAll()
        }
        let most = await counter.most
        XCTAssertEqual(most, 1)
        let busy = await gate.isBusy
        XCTAssertFalse(busy)
    }

    func testAFailedRunLetsTheNextOneIn() async throws {
        let gate = SerialGate()
        struct Oops: Error {}
        do {
            try await gate.run { throw Oops() }
            XCTFail("should throw")
        } catch is Oops {}
        let value = try await gate.run { 3 }
        XCTAssertEqual(value, 3)
    }

    actor Overlap {
        var now = 0
        var most = 0
        func enter() { now += 1; most = max(most, now) }
        func leave() { now -= 1 }
    }
}

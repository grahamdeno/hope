import XCTest
@testable import HopeCore

/// Press-and-hold seek on a full-screen video: zones, the forward rate ramp, rewind steps and labels.
final class VideoSeekTests: XCTestCase {
    func testZoneSplitsTheScreenIntoThirds() {
        XCTAssertEqual(VideoSeek.zone(x: 0, width: 300), .rewind)
        XCTAssertEqual(VideoSeek.zone(x: 99, width: 300), .rewind)
        XCTAssertEqual(VideoSeek.zone(x: 100, width: 300), .middle)
        XCTAssertEqual(VideoSeek.zone(x: 150, width: 300), .middle)
        XCTAssertEqual(VideoSeek.zone(x: 200, width: 300), .middle)
        XCTAssertEqual(VideoSeek.zone(x: 201, width: 300), .fastForward)
        XCTAssertEqual(VideoSeek.zone(x: 300, width: 300), .fastForward)
        XCTAssertEqual(VideoSeek.zone(x: 400, width: 300), .fastForward)
        XCTAssertEqual(VideoSeek.zone(x: -1, width: 300), .rewind)
    }

    func testZoneRejectsBadWidth() {
        XCTAssertEqual(VideoSeek.zone(x: 10, width: 0), .middle)
        XCTAssertEqual(VideoSeek.zone(x: 10, width: -100), .middle)
        XCTAssertEqual(VideoSeek.zone(x: 10, width: .nan), .middle)
        XCTAssertEqual(VideoSeek.zone(x: .nan, width: 300), .middle)
        XCTAssertEqual(VideoSeek.zone(x: .infinity, width: 300), .middle)
    }

    func testDirectionForZone() {
        XCTAssertEqual(VideoSeek.direction(for: .rewind), .backward)
        XCTAssertEqual(VideoSeek.direction(for: .fastForward), .forward)
        XCTAssertNil(VideoSeek.direction(for: .middle))
    }

    func testForwardRateRampsFrom2xTo4x() {
        XCTAssertEqual(VideoSeek.forwardRate(held: 0), 2, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.forwardRate(held: 0.75), 3, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.forwardRate(held: 1.5), 4, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.forwardRate(held: 5), 4, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.forwardRate(held: -1), 2, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.forwardRate(held: .nan), 2, accuracy: 0.0001)
    }

    func testRewindStepRampsAndRateMatches() {
        XCTAssertEqual(VideoSeek.rewindStep(held: 0), 0.5, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.rewindStep(held: 1.5), 1.0, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.rewindStep(held: 4), 1.0, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.rewindRate(held: 0), 5, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.rewindRate(held: 1.5), 10, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.rewindInterval, 0.1, accuracy: 0.0001)
    }

    func testClampedTime() {
        XCTAssertEqual(VideoSeek.clamped(time: 4, duration: 10), 4)
        XCTAssertEqual(VideoSeek.clamped(time: -2, duration: 10), 0)
        XCTAssertEqual(VideoSeek.clamped(time: 12, duration: 10), 10)
        XCTAssertEqual(VideoSeek.clamped(time: 4, duration: 0), 0)
        XCTAssertEqual(VideoSeek.clamped(time: 4, duration: -3), 0)
        XCTAssertEqual(VideoSeek.clamped(time: .nan, duration: 10), 0)
        XCTAssertEqual(VideoSeek.clamped(time: 4, duration: .nan), 0)
    }

    func testJumpTenSecondsAndClampsAtEnds() {
        XCTAssertEqual(VideoSeek.jumped(from: 20, direction: .forward, duration: 60), 30)
        XCTAssertEqual(VideoSeek.jumped(from: 20, direction: .backward, duration: 60), 10)
        XCTAssertEqual(VideoSeek.jumped(from: 55, direction: .forward, duration: 60), 60)
        XCTAssertEqual(VideoSeek.jumped(from: 3, direction: .backward, duration: 60), 0)
        XCTAssertEqual(VideoSeek.jump, 10)
    }

    func testRewoundAppliesTheCurrentStep() {
        XCTAssertEqual(VideoSeek.rewound(from: 10, held: 0, duration: 30), 9.5, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.rewound(from: 10, held: 1.5, duration: 30), 9.0, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.rewound(from: 0.2, held: 0, duration: 30), 0, accuracy: 0.0001)
    }

    func testIndicatorLabels() {
        XCTAssertEqual(VideoSeek.indicator(.forward, held: 0), "» 2x")
        XCTAssertEqual(VideoSeek.indicator(.forward, held: 1.5), "» 4x")
        XCTAssertEqual(VideoSeek.indicator(.backward, held: 0), "« 5x")
        XCTAssertEqual(VideoSeek.indicator(.backward, held: 1.5), "« 10x")
        XCTAssertEqual(VideoSeek.formatRate(2), "2x")
        XCTAssertEqual(VideoSeek.formatRate(2.5), "2.5x")
        XCTAssertEqual(VideoSeek.formatRate(2.333), "2.3x")
        XCTAssertEqual(VideoSeek.formatRate(.nan), "0x")
    }

    func testProgress() {
        XCTAssertEqual(VideoSeek.progress(time: 0, duration: 10), 0)
        XCTAssertEqual(VideoSeek.progress(time: 5, duration: 10), 0.5, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.progress(time: 10, duration: 10), 1)
        XCTAssertEqual(VideoSeek.progress(time: 12, duration: 10), 1)
        XCTAssertEqual(VideoSeek.progress(time: -1, duration: 10), 0)
        XCTAssertEqual(VideoSeek.progress(time: 5, duration: 0), 0)
        XCTAssertEqual(VideoSeek.progress(time: 5, duration: .nan), 0)
        XCTAssertEqual(VideoSeek.progress(time: .nan, duration: 10), 0)
    }

    func testHoldDelayAndMoveSlop() {
        XCTAssertEqual(VideoSeek.holdDelay, 0.2, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.moveSlop, 16, accuracy: 0.0001)
        XCTAssertEqual(VideoSeek.rampDuration, 1.5, accuracy: 0.0001)
    }
}

/// Swipe down to close a full-screen video, from a still press or in the middle of a hold.
final class VideoSwipeDownTests: XCTestCase {
    func testDownwardMoveStartsDismiss() {
        XCTAssertTrue(VideoSeek.startsDismiss(dx: 2, dy: 20))
        XCTAssertFalse(VideoSeek.startsDismiss(dx: 2, dy: 10))      // inside the slop
        XCTAssertFalse(VideoSeek.startsDismiss(dx: 25, dy: 20))     // mostly sideways
        XCTAssertFalse(VideoSeek.startsDismiss(dx: 0, dy: -30))     // upward
        XCTAssertFalse(VideoSeek.startsDismiss(dx: .nan, dy: 30))
    }

    func testHoldTurnsIntoDismissOnlyOnAClearDownwardDrag() {
        XCTAssertTrue(VideoSeek.holdBecomesDismiss(dx: 10, dy: 80))
        XCTAssertFalse(VideoSeek.holdBecomesDismiss(dx: 5, dy: 40))   // small wobble keeps seeking
        XCTAssertFalse(VideoSeek.holdBecomesDismiss(dx: 50, dy: 80))  // too diagonal
        XCTAssertFalse(VideoSeek.holdBecomesDismiss(dx: 0, dy: -100))
        XCTAssertFalse(VideoSeek.holdBecomesDismiss(dx: 0, dy: .infinity))
    }

    func testBackdropFadesWithTheDrag() {
        XCTAssertEqual(VideoSeek.dismissBackdropOpacity(drag: 0), 1)
        XCTAssertEqual(VideoSeek.dismissBackdropOpacity(drag: -20), 1)
        XCTAssertEqual(VideoSeek.dismissBackdropOpacity(drag: 150), 0.5, accuracy: 0.001)
        XCTAssertEqual(VideoSeek.dismissBackdropOpacity(drag: 600), 0)
        XCTAssertEqual(VideoSeek.dismissBackdropOpacity(drag: .nan), 1)
    }

    func testScrubBandIsTheBottomStrip() {
        XCTAssertTrue(VideoSeek.inScrubBand(y: 800, height: 844))
        XCTAssertTrue(VideoSeek.inScrubBand(y: 694, height: 844))
        XCTAssertFalse(VideoSeek.inScrubBand(y: 693, height: 844))
        XCTAssertFalse(VideoSeek.inScrubBand(y: 400, height: 844))
        // A short view keeps the strip to its bottom third.
        XCTAssertFalse(VideoSeek.inScrubBand(y: 150, height: 300))
        XCTAssertTrue(VideoSeek.inScrubBand(y: 250, height: 300))
        XCTAssertFalse(VideoSeek.inScrubBand(y: 10, height: 0))
    }

    func testScrubStartsOnlySideways() {
        XCTAssertTrue(VideoSeek.scrubStarts(dx: 12, dy: 3))
        XCTAssertTrue(VideoSeek.scrubStarts(dx: -12, dy: 3))
        XCTAssertFalse(VideoSeek.scrubStarts(dx: 3, dy: 12))
        XCTAssertFalse(VideoSeek.scrubStarts(dx: 0, dy: 0))
    }

    func testScrubTimeFollowsTheBar() {
        XCTAssertEqual(VideoSeek.scrubTime(x: 20, width: 440, duration: 100), 0, accuracy: 0.001)
        XCTAssertEqual(VideoSeek.scrubTime(x: 220, width: 440, duration: 100), 50, accuracy: 0.001)
        XCTAssertEqual(VideoSeek.scrubTime(x: 420, width: 440, duration: 100), 100, accuracy: 0.001)
        XCTAssertEqual(VideoSeek.scrubTime(x: -50, width: 440, duration: 100), 0, accuracy: 0.001)
        XCTAssertEqual(VideoSeek.scrubTime(x: 999, width: 440, duration: 100), 100, accuracy: 0.001)
        XCTAssertEqual(VideoSeek.scrubTime(x: 220, width: 440, duration: 0), 0)
    }

    func testClock() {
        XCTAssertEqual(VideoSeek.clock(65), "1:05")
        XCTAssertEqual(VideoSeek.clock(3725), "1:02:05")
        XCTAssertEqual(VideoSeek.clock(-3), "0:00")
    }
}

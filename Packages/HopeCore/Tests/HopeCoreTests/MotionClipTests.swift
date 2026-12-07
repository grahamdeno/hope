import XCTest
@testable import HopeCore

/// Moving clips of one photo: keyframes by her photo model, forward and back, in-betweens along the flow.
final class MotionClipTests: XCTestCase {
    func testBeatsSplitHisStepsAcrossTheKeyframes() {
        let beats = MotionClip.beats("STEP_A, STEP_B then STEP_C", count: 5)
        XCTAssertEqual(beats.count, 5)
        XCTAssertEqual(beats.first, "step_a")
        XCTAssertEqual(beats.last, "step_c")
        XCTAssertTrue(beats.contains("step_b"))
        // Order is kept: no step comes back after a later one.
        let order = beats.map { ["step_a", "step_b", "step_c"].firstIndex(of: $0)! }
        XCTAssertEqual(order, order.sorted())
    }

    func testMoreStepsThanKeyframesAreThinned() {
        let beats = MotionClip.beats("A1, A2, A3, A4, A5, A6, A7, A8, A9, A10", count: 5)
        XCTAssertEqual(beats.count, 5)
        XCTAssertEqual(beats.first, "a1")
        XCTAssertEqual(Set(beats).count, 5)
    }

    func testNoWordsUseTheRestingBeats() {
        XCTAssertEqual(MotionClip.beats("  ", count: 5), MotionClip.restingBeats)
        XCTAssertEqual(MotionClip.beats("", count: 0), [])
    }

    func testStrengthRisesStepByStepAndStaysLow() {
        let values = (0..<MotionClip.drawnKeyframes).map { MotionClip.strength(index: $0) }
        XCTAssertEqual(values.first, MotionClip.lowStrength)
        XCTAssertEqual(values.last, MotionClip.highStrength)
        XCTAssertEqual(values, values.sorted())
        // Low enough that the photo (her face, the room) stays.
        XCTAssertLessThan(MotionClip.highStrength, 0.5)
    }

    func testPingPongNeverRepeatsTheEndsSoTheLoopDoesntJump() {
        XCTAssertEqual(MotionClip.pingPong(count: 4), [0, 1, 2, 3, 2, 1])
        XCTAssertEqual(MotionClip.pingPong(count: 2), [0, 1])
        XCTAssertEqual(MotionClip.pingPong(count: 0), [])
    }

    func testPoseStepGoesAfterTheAdultOpening() {
        let base = "photo, TRIGGER_A, adult woman, late 20s, SCENE_A, LIGHT_A"
        let made = MotionClip.prompt(base, beat: "STEP_A")
        XCTAssertTrue(made.hasPrefix("photo, TRIGGER_A, adult woman, STEP_A"))
        XCTAssertTrue(made.hasSuffix("LIGHT_A"))
        XCTAssertEqual(MotionClip.prompt(base, beat: " "), base)
        // No adult part found: after the first three parts, never first.
        XCTAssertEqual(MotionClip.prompt("P1, P2, P3, P4", beat: "S"), "P1, P2, P3, S, P4")
    }

    func testTheClipIsLongerThanTheOldGIF() {
        let frames = MotionClip.frameCount(keyframes: MotionClip.drawnKeyframes + 1)
        XCTAssertEqual(frames, 10 * (MotionClip.inBetweens + 1))
        XCTAssertGreaterThan(MotionClip.seconds(), Double(ChatGIF.frameCount) * ChatGIF.frameDelay * 3)
    }

    func testEstimateCountsTheWarmUpOnlyWhenCold() {
        let cold = MotionClip.estimateMinutes(warm: false), warm = MotionClip.estimateMinutes(warm: true)
        XCTAssertGreaterThanOrEqual(cold.lowerBound, warm.lowerBound + 5)
        XCTAssertLessThanOrEqual(warm.upperBound, 10)
        XCTAssertTrue(MotionClip.startNote(warm: true).contains("minutes"))
    }

    func testTypedAskFindsThePose() {
        XCTAssertEqual(MotionClip.pose(fromAsk: "make it move: STEP_A and STEP_B"), "step_a and step_b")
        XCTAssertEqual(MotionClip.pose(fromAsk: "can you animate this so you stretch slowly"), "you stretch slowly")
        XCTAssertEqual(MotionClip.pose(fromAsk: "make it a gif of you waving slowly"), "waving slowly")
    }

    func testPlainAsksHaveNoPose() {
        for ask in ["turn this into a gif", "make it a gif", "gif it please", "can you make this move", "animate this",
                    "could you animate it", "Turn this into a GIF!"] {
            XCTAssertNil(MotionClip.pose(fromAsk: ask), ask)
        }
    }

    func testPosesAreKeptPerReplyAndCleared() {
        let defaults = UserDefaults(suiteName: "MotionClipTests")!
        defaults.removePersistentDomain(forName: "MotionClipTests")
        let id = UUID()
        XCTAssertNil(MotionClip.pose(for: id, defaults: defaults))
        MotionClip.savePose("", for: id, defaults: defaults)
        XCTAssertEqual(MotionClip.pose(for: id, defaults: defaults), "")
        MotionClip.savePose("STEP_A", for: id, defaults: defaults)
        XCTAssertEqual(MotionClip.pose(for: id, defaults: defaults), "STEP_A")
        MotionClip.clearPose(for: id, defaults: defaults)
        XCTAssertNil(MotionClip.pose(for: id, defaults: defaults))
    }

    func testAdultCheckStopsOnTheSourceAndNeedsTwoFrames() {
        XCTAssertEqual(MotionClip.afterCheck([true, true, false, true]), .keep([0, 1, 3]))
        XCTAssertEqual(MotionClip.afterCheck([false, true, true]), .stop)
        XCTAssertEqual(MotionClip.afterCheck([true, false, false]), .stop)
        XCTAssertEqual(MotionClip.afterCheck([]), .stop)
    }
}

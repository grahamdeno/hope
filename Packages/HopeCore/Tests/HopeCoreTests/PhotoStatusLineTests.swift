import XCTest
@testable import HopeCore

/// His request (2026-12-08): a status bubble that updates as the photo is made.
final class PhotoStatusLineTests: XCTestCase {
    func testWarmingBeforeAnyStep() {
        let line = PhotoStatusLine.line(phase: .loading, fraction: 0, secondsLeft: nil, firstLoad: false)
        XCTAssertEqual(line.stage, .warming)
        XCTAssertNil(line.detail)
        XCTAssertNotNil(PhotoStatusLine.line(phase: nil, fraction: 0, secondsLeft: nil, firstLoad: true).detail)
    }

    func testDrawingShowsPercentAndTimeLeft() {
        let line = PhotoStatusLine.line(phase: .drawing(step: 10, of: 24), fraction: 0.42, secondsLeft: 95, firstLoad: false)
        XCTAssertEqual(line.stage, .drawing)
        XCTAssertEqual(line.title, "Drawing · 42%")
        XCTAssertEqual(line.detail, "about 2 min left")
        XCTAssertEqual(line.fraction, 0.42)
    }

    func testLaterStages() {
        XCTAssertEqual(PhotoStatusLine.line(phase: .decoding, fraction: 1, secondsLeft: nil, firstLoad: false).stage, .finishing)
        XCTAssertEqual(PhotoStatusLine.line(phase: .sharpening(tile: 1, of: 4), fraction: 1, secondsLeft: nil, firstLoad: false).stage, .finishing)
        XCTAssertEqual(PhotoStatusLine.line(phase: .checking, fraction: 1, secondsLeft: nil, firstLoad: false).stage, .checking)
        XCTAssertEqual(PhotoStatusLine.line(phase: .cooling, fraction: 0, secondsLeft: nil, firstLoad: false).stage, .cooling)
    }

    func testRetryNoteUntilTheRedrawDraws() {
        let note = "Didn't pass the check. Drawing a new one…"
        let waiting = PhotoStatusLine.line(phase: .loading, fraction: 0, secondsLeft: nil, firstLoad: false, retryNote: note)
        XCTAssertEqual(waiting.stage, .redrawing)
        XCTAssertEqual(waiting.title, note)
        let drawing = PhotoStatusLine.line(phase: .drawing(step: 5, of: 24), fraction: 0.2, secondsLeft: nil, firstLoad: false, retryNote: note)
        XCTAssertEqual(drawing.title, "Drawing a new one · 20%")
    }

    func testTimeLeftWords() {
        XCTAssertNil(PhotoStatusLine.timeLeft(nil))
        XCTAssertEqual(PhotoStatusLine.timeLeft(30), "under a minute left")
        XCTAssertEqual(PhotoStatusLine.timeLeft(61), "about 2 min left")
    }
}

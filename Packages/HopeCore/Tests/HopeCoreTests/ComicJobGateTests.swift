import XCTest
@testable import HopeCore

/// "Write the missing pages" after a comic stalls (build 17).
final class ComicJobGateTests: XCTestCase {
    let comic = UUID()

    func testRunningJobBlocksButStalledJobIsReplaced() {
        var gate = ComicJobGate()
        let start = Date()
        XCTAssertEqual(gate.decide(comic, now: start), .start)
        let old = gate.start(comic, now: start)
        XCTAssertEqual(gate.decide(comic, now: start.addingTimeInterval(60)), .busy)
        gate.touch(comic, now: start.addingTimeInterval(200))
        XCTAssertEqual(gate.decide(comic, now: start.addingTimeInterval(400)), .busy)
        // No progress for longer than stallAfter: a new request replaces it.
        XCTAssertEqual(gate.decide(comic, now: start.addingTimeInterval(200 + ComicJobGate.stallAfter + 1)), .replace)
        let new = gate.start(comic, now: start.addingTimeInterval(600))
        // The stalled one finishing late doesn't clear the new one.
        XCTAssertFalse(gate.finish(comic, token: old))
        XCTAssertTrue(gate.isActive(comic))
        XCTAssertTrue(gate.finish(comic, token: new))
        XCTAssertEqual(gate.decide(comic), .start)
    }

    func testBackgroundExpiryCountsAsStalledRightAway() {
        var gate = ComicJobGate()
        let now = Date()
        gate.start(comic, now: now)
        gate.markStopped(comic)
        gate.touch(comic, now: now) // a stopped job's late progress doesn't revive it
        XCTAssertEqual(gate.decide(comic, now: now.addingTimeInterval(1)), .replace)
    }

    func testSuspendedTimeIsNotAStall() {
        var gate = ComicJobGate()
        let now = Date()
        gate.start(comic, now: now)
        gate.skip(3600)
        XCTAssertEqual(gate.decide(comic, now: now.addingTimeInterval(3600 + 30)), .busy)
    }

    func testAfterRelaunchNothingBlocks() {
        // A fresh launch has no running jobs; the saved queue still says what to resume.
        XCTAssertEqual(ComicJobGate().decide(comic), .start)
        var queue = PendingRenders()
        queue.add(.init(messageID: comic, isGIF: false, seed: nil, work: .comic))
        let resumed = PendingRenders.decode(queue.encoded())
        XCTAssertEqual(resumed.jobs.map(\.kind), [.comic])
    }

    func testResumeWritesMissingPagesFirst() {
        var written = Comics.Page(layout: .two)
        written.panels = [Comics.Panel(scene: "SCENE_A", dialogue: "LINE_A"), Comics.Panel(scene: "SCENE_B", caption: "CAPTION_B")]
        let blank = Comics.Page(layout: .three)
        XCTAssertEqual(ComicNext.action(pages: [written, blank], coverDrawn: false), .write)
        XCTAssertEqual(ComicNext.action(pages: [written], coverDrawn: false), .draw)
        var drawn = written
        for i in drawn.panels.indices { drawn.panels[i].fileName = "FILE_\(i)" }
        XCTAssertEqual(ComicNext.action(pages: [drawn], coverDrawn: true), .nothing)
        // A panel she couldn't write is still listed, so the button stays and tries it again.
        var failed = blank
        failed.panels[0].note = Comics.unwrittenNote("ERROR_A")
        XCTAssertEqual(ComicNext.action(pages: [written, failed], coverDrawn: true), .write)
    }

    func testMissingModelIsNamedNotSilent() {
        XCTAssertEqual(ComicNext.missing(for: .write, chatReady: false, pictureReady: true), .chatModel)
        XCTAssertNil(ComicNext.missing(for: .write, chatReady: true, pictureReady: false))
        XCTAssertEqual(ComicNext.missing(for: .draw, chatReady: true, pictureReady: false), .pictureModel)
        XCTAssertFalse(ComicNext.message(.chatModel).isEmpty)
    }
}

import XCTest
@testable import HopeCore

final class BackgroundJobsTests: XCTestCase {
    func testRemoveAllKeepsTheLivePhoto() {
        var queue = PendingRenders()
        let live = UUID(), other = UUID()
        queue.add(.init(messageID: other, isGIF: false, seed: 1))
        queue.add(.init(messageID: live, isGIF: false, seed: 2))
        queue.removeAll(except: live)
        XCTAssertEqual(queue.jobs.map(\.messageID), [live])
        queue.removeAll()
        XCTAssertTrue(queue.jobs.isEmpty)
    }

    func testAddReplacesAndRemoves() {
        var queue = PendingRenders()
        let a = UUID(), b = UUID()
        queue.add(.init(messageID: a, isGIF: false, seed: 7))
        queue.add(.init(messageID: b, isGIF: true, seed: nil))
        queue.add(.init(messageID: a, isGIF: false, seed: 9))
        XCTAssertEqual(queue.jobs.map(\.messageID), [b, a])
        XCTAssertEqual(queue.jobs.last?.seed, 9)
        queue.remove(b)
        XCTAssertEqual(queue.jobs.map(\.messageID), [a])
    }

    func testCheckpointClampsAndSurvivesRoundTrip() {
        var queue = PendingRenders()
        let a = UUID()
        queue.add(.init(messageID: a, isGIF: false, seed: 1))
        queue.checkpoint(a, fraction: 1.7)
        queue.checkpoint(UUID(), fraction: 0.5) // unknown job: no change
        XCTAssertEqual(queue.jobs.first?.fraction, 1)
        XCTAssertNotNil(queue.jobs.first?.checkpointedAt)
        queue.checkpoint(a, fraction: .nan)
        XCTAssertEqual(queue.jobs.first?.fraction, 0)
        let back = PendingRenders.decode(queue.encoded())
        XCTAssertEqual(back, queue)
    }

    func testCorruptOrTruncatedDataGivesEmptyQueue() {
        var queue = PendingRenders()
        queue.add(.init(messageID: UUID(), isGIF: true, seed: 3))
        let data = queue.encoded()
        XCTAssertEqual(PendingRenders.decode(data.prefix(data.count / 2)).jobs, [])
        XCTAssertEqual(PendingRenders.decode(Data("not json".utf8)).jobs, [])
        XCTAssertEqual(PendingRenders.decode(nil).jobs, [])
    }

    func testStaleJobsDroppedAndCapKept() {
        let now = Date()
        var queue = PendingRenders()
        queue.add(.init(messageID: UUID(), isGIF: false, seed: 1, startedAt: now.addingTimeInterval(-PendingRenders.maxAge - 10)))
        let fresh = UUID()
        queue.add(.init(messageID: fresh, isGIF: false, seed: 2, startedAt: now.addingTimeInterval(-60)))
        XCTAssertEqual(queue.takeResumable(now: now).map(\.messageID), [fresh])
        for _ in 0..<20 { queue.add(.init(messageID: UUID(), isGIF: false, seed: nil)) }
        XCTAssertEqual(queue.jobs.count, PendingRenders.maxJobs)
    }

    func testPlanAndWording() {
        XCTAssertEqual(BackgroundPolicy.plan(continuedAvailable: true, gpuSupported: true), .continuedProcessing(gpu: true))
        XCTAssertEqual(BackgroundPolicy.plan(continuedAvailable: true, gpuSupported: false), .continuedProcessing(gpu: false))
        XCTAssertEqual(BackgroundPolicy.plan(continuedAvailable: false, gpuSupported: true), .shortTime)
        XCTAssertEqual(BackgroundPolicy.readyNotice(isGIF: false), "Your photo is ready")
        XCTAssertEqual(BackgroundPolicy.readyNotice(isGIF: true), "Your GIF is ready")
        XCTAssertEqual(BackgroundPolicy.subtitle(fraction: 0), "Processing…")
        XCTAssertEqual(BackgroundPolicy.subtitle(fraction: 0.456), "Processing…")
        XCTAssertEqual(BackgroundPolicy.subtitle(fraction: 0.899), "Processing…")
        XCTAssertEqual(BackgroundPolicy.subtitle(fraction: 0.9), "Almost done…")
        XCTAssertEqual(BackgroundPolicy.subtitle(fraction: 1), "Almost done…")
        XCTAssertEqual(BackgroundPolicy.title(.photo), "Working")
        XCTAssertEqual(BackgroundPolicy.title(.gif), "Working")
        XCTAssertEqual(BackgroundPolicy.title(.comic), "Working")
        XCTAssertEqual(BackgroundPolicy.title(.caption), "Working")
        XCTAssertEqual(BackgroundPolicy.title(.download), "Working")
        XCTAssertEqual(BackgroundPolicy.title(isGIF: true), "Working")
        let id = UUID()
        XCTAssertEqual(BackgroundPolicy.identifierPrefix, "com.grahamdeno.hope.task.")
        XCTAssertTrue(BackgroundPolicy.identifier(job: id).hasPrefix(BackgroundPolicy.identifierPrefix))
        XCTAssertTrue(BackgroundPolicy.identifier(job: id).hasSuffix(id.uuidString))
    }

    func testComicAndCaptionJobs() throws {
        var queue = PendingRenders()
        let comic = UUID()
        queue.add(.init(messageID: comic, isGIF: false, seed: nil, work: .comic))
        let back = PendingRenders.decode(queue.encoded())
        XCTAssertEqual(back.jobs.first?.kind, .comic)
        // A queue saved by build 14 (no kind) still reads, as a photo or GIF.
        let old = Data(#"{"jobs":[{"messageID":"\#(UUID().uuidString)","isGIF":true,"fraction":0.5,"startedAt":0}]}"#.utf8)
        XCTAssertEqual(PendingRenders.decode(old).jobs.first?.kind, .gif)
        XCTAssertEqual(BackgroundPolicy.readyNotice(.comic), "Your comic is ready")
        XCTAssertEqual(BackgroundPolicy.readyNotice(.caption), "Your captioned photo is ready")
        XCTAssertEqual(BackgroundPolicy.title(.comic), "Working")
    }

    func testTouchAndCheckpointRefreshAge() {
        let now = Date()
        var queue = PendingRenders()
        let id = UUID()
        queue.add(.init(messageID: id, isGIF: false, seed: nil, startedAt: now.addingTimeInterval(-PendingRenders.maxAge - 10),
                        work: .comic))
        queue.touch(id, at: now)
        XCTAssertEqual(queue.takeResumable(now: now).map(\.messageID), [id])
        var stale = PendingRenders()
        stale.add(.init(messageID: id, isGIF: false, seed: nil, startedAt: now.addingTimeInterval(-PendingRenders.maxAge - 10),
                        work: .comic))
        stale.checkpoint(id, fraction: 0.4, at: now)
        XCTAssertEqual(stale.jobs.first?.fraction, 0.4)
        XCTAssertEqual(stale.takeResumable(now: now).map(\.messageID), [id])
    }
}

import XCTest
@testable import HopeCore

/// She sends what's in her stash first, at random: every file once, then round 2, 3 and on; new imports first.
final class HerStashTests: XCTestCase {
    func testRoundsWithoutRepeatsInsideARound() {
        let files = ["A.mp4", "B.png", "C.gif"]
        var counts: [String: Int] = [:]
        for round in 1...4 {
            var seen: Set<String> = []
            for r in 0..<3 {
                let pick = HerStash.pick(from: files, counts: counts, random: r * 7 + round)!
                XCTAssertFalse(seen.contains(pick.file), "round \(round)")
                seen.insert(pick.file)
                counts = pick.counts
            }
            XCTAssertEqual(seen, Set(files))
            XCTAssertEqual(Set(counts.values), [round])
        }
    }

    func testNewImportsGoOutBeforeRepeats() {
        var counts = ["A.mp4": 2, "B.mp4": 3]
        let files = ["A.mp4", "B.mp4", "NEW1.mp4", "NEW2.mp4"]
        var firstTwo: Set<String> = []
        for r in 0..<2 {
            let pick = HerStash.pick(from: files, counts: counts, random: r)!
            firstTwo.insert(pick.file)
            counts = pick.counts
        }
        XCTAssertEqual(firstTwo, ["NEW1.mp4", "NEW2.mp4"])
        // They keep going first until they've been sent as often as the least-sent old one.
        XCTAssertTrue(HerStash.pick(from: files, counts: counts, random: 9)!.file.hasPrefix("NEW"))
        counts = ["A.mp4": 2, "B.mp4": 3, "NEW1.mp4": 3, "NEW2.mp4": 3]
        XCTAssertEqual(HerStash.pick(from: files, counts: counts, random: 9)!.file, "A.mp4")
    }

    func testUnsentGoOldestFirstAndOnlySentAreRevealed() {
        let files = ["her-300-c.png", "her-100-a.png", "her-200-b.mp4"]
        var counts = ["her-200-b.mp4": 0]
        var order: [String] = []
        for r in 0..<3 {
            let pick = HerStash.pick(from: files, counts: counts, random: r * 13)!
            order.append(pick.file)
            counts = pick.counts
        }
        XCTAssertEqual(order, ["her-100-a.png", "her-200-b.mp4", "her-300-c.png"])
        XCTAssertFalse(HerStash.isRevealed("her-400-d.png", counts: counts))
        XCTAssertTrue(HerStash.isRevealed("her-100-a.png", counts: counts))
        XCTAssertEqual(HerStash.waitingCount(files + ["her-400-d.png", "notes.txt"], counts: counts), 1)
    }

    func testRemovedFilesDropOutAndOthersAreSkipped() {
        let pick = HerStash.pick(from: ["A.mp4", "notes.txt"], counts: ["GONE.png": 4], random: 5)!
        XCTAssertEqual(pick.file, "A.mp4")
        XCTAssertEqual(pick.counts, ["A.mp4": 1])
        XCTAssertNil(HerStash.pick(from: ["notes.txt"], counts: [:], random: 0))
        XCTAssertNil(HerStash.pick(from: [], counts: [:], random: 0))
    }

    func testKinds() {
        XCTAssertEqual(HerStash.kind(ofExtension: "MP4"), .video)
        XCTAssertEqual(HerStash.kind(ofExtension: "gif"), .gif)
        XCTAssertEqual(HerStash.kind(ofExtension: "jpeg"), .picture)
        XCTAssertNil(HerStash.kind(ofExtension: "txt"))
        XCTAssertFalse(HerStash.line(random: -3).isEmpty)
        XCTAssertTrue(HerStash.instruction(kind: .video).contains("clip"))
    }
}

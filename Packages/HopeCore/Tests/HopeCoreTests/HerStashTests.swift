import XCTest
@testable import HopeCore

/// She sends what's in her stash first, at random, no repeats until all have gone.
final class HerStashTests: XCTestCase {
    func testNoRepeatsUntilEverythingIsSent() {
        let files = ["A.mp4", "B.png", "C.gif"]
        var sent: [String] = []
        var seen: Set<String> = []
        for r in 0..<3 {
            let pick = HerStash.pick(from: files, sent: sent, random: r * 7)!
            XCTAssertFalse(seen.contains(pick.file))
            seen.insert(pick.file)
            sent = pick.sent
        }
        XCTAssertEqual(seen, Set(files))
        // A new round starts once all are sent.
        let next = HerStash.pick(from: files, sent: sent, random: 1)!
        XCTAssertEqual(next.sent, [next.file])
    }

    func testRemovedFilesDropOutAndOthersAreSkipped() {
        let pick = HerStash.pick(from: ["A.mp4", "notes.txt"], sent: ["GONE.png"], random: 5)!
        XCTAssertEqual(pick.file, "A.mp4")
        XCTAssertEqual(pick.sent, ["A.mp4"])
        XCTAssertNil(HerStash.pick(from: ["notes.txt"], sent: [], random: 0))
        XCTAssertNil(HerStash.pick(from: [], sent: [], random: 0))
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

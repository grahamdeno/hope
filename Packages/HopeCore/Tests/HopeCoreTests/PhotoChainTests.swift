import XCTest
@testable import HopeCore

/// t136u: repeated photo requests must not feed outputs back in as img2img starting images.
final class PhotoChainTests: XCTestCase {
    private struct Photo { let id = UUID(); var root: UUID? }

    /// Plays a run of requests; each new photo records where its pixels came from.
    private func play(_ asks: [String]) -> [(photo: Photo, start: UUID?)] {
        var out: [(photo: Photo, start: UUID?)] = []
        var last = Photo(root: nil)
        out.append((last, nil))
        for ask in asks {
            let intent = PhotoContinuity.intent(ask, hasLastPhoto: true)
            let start = PhotoContinuity.startImage(intent: intent, lastID: last.id, lastRoot: last.root)
            let next = Photo(root: start)
            out.append((next, start))
            last = next
        }
        return out
    }

    func testPlainNewPicsAreDrawnFresh() {
        let run = play(["send me a new pic", "another one", "send me a pic", "one more please", "a pic of you now"])
        for step in run.dropFirst() { XCTAssertNil(step.start, "a plain request must not start from the last photo") }
    }

    func testEditsAlwaysStartFromTheChainsFirstPhoto() {
        let run = play(["same but in red", "same but smiling", "that photo again but outside", "same but with your hair up"])
        let first = run[0].photo.id
        for step in run.dropFirst() { XCTAssertEqual(step.start, first, "edits never chain outputs") }
        let outputs = Set(run.dropFirst().map(\.photo.id))
        XCTAssertTrue(run.compactMap(\.start).allSatisfy { !outputs.contains($0) })
    }

    func testMixedRunNeverChains() {
        let run = play(["send me a new pic", "same but in red", "same but at night", "send me a new pic", "same but smiling"])
        XCTAssertNil(run[1].start)
        XCTAssertEqual(run[2].start, run[1].photo.id)
        XCTAssertEqual(run[3].start, run[1].photo.id)
        XCTAssertNil(run[4].start)
        XCTAssertEqual(run[5].start, run[4].photo.id)
        XCTAssertEqual(PhotoContinuity.strength(.edit), 0.5)
        XCTAssertNotEqual(PhotoContinuity.followOnSeed(42), 42)
        XCTAssertNotEqual(PhotoContinuity.followOnSeed(UInt32.max &- 7918), 0)
    }
}

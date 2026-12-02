import XCTest
@testable import HopeCore

/// The chat-model download (his report: waiting with no progress on a 3-part model).
final class ResumableDownloadTests: XCTestCase {
    func testPicksUpWhereItStopped() {
        XCTAssertNil(ResumableDownload.rangeHeader(have: 0, size: 100))
        XCTAssertEqual(ResumableDownload.rangeHeader(have: 40, size: 100), "bytes=40-")
        XCTAssertNil(ResumableDownload.rangeHeader(have: 100, size: 100))
        XCTAssertEqual(ResumableDownload.reply(status: 206, have: 40, size: 100), .append)
        XCTAssertEqual(ResumableDownload.reply(status: 200, have: 40, size: 100), .restart)
        XCTAssertEqual(ResumableDownload.reply(status: 416, have: 100, size: 100), .complete)
        XCTAssertEqual(ResumableDownload.reply(status: 403, have: 40, size: 100), .failed(403))
        XCTAssertEqual(ResumableDownload.usable(have: 140, size: 100), 0)
    }

    func testStallIsNoticed() {
        let now = Date()
        XCTAssertFalse(ResumableDownload.isStalled(lastByteAt: now.addingTimeInterval(-10), now: now))
        XCTAssertTrue(ResumableDownload.isStalled(lastByteAt: now.addingTimeInterval(-ResumableDownload.stallAfter - 1), now: now))
    }

    func testPartText() {
        let text = ResumableDownload.detail(part: 1, of: 3, written: 0, size: 1_600_000_000)
        XCTAssertTrue(text.hasPrefix("Part 1 of 3 · "), text)
        XCTAssertFalse(ResumableDownload.detail(part: 1, of: 1, written: 5, size: 10).contains("Part"))
    }

    /// The download as a whole: drops twice part-way, and the second reply ignores the Range;
    /// every byte still lands once, in order.
    func testResumeAssemblesTheWholeFile() {
        let file = (0..<1000).map { UInt8($0 % 251) }
        var partial: [UInt8] = []
        let drops = [300, 650]
        var attempt = 0
        while partial.count < file.count, attempt < ResumableDownload.attempts {
            let have = Int64(partial.count)
            let ignoresRange = attempt == 1
            let status = have > 0 && !ignoresRange ? 206 : 200
            switch ResumableDownload.reply(status: status, have: have, size: Int64(file.count)) {
            case .append: break
            case .restart: partial.removeAll()
            case .complete, .failed: XCTFail("unexpected")
            }
            let from = partial.count
            let to = attempt < drops.count ? drops[attempt] : file.count
            partial += file[from..<max(from, to)]
            attempt += 1
        }
        XCTAssertEqual(partial, file)
    }
}

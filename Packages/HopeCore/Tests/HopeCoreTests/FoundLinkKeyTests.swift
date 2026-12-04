import XCTest
@testable import HopeCore

final class FoundLinkKeyTests: XCTestCase {
    private func key(_ s: String) -> String { FoundLinkKey.key(URL(string: s)!) }

    func testRedditPostFormsMatch() {
        let a = key("https://www.reddit.com/r/SUB_A/comments/abc123/title_a/?utm_source=share&utm_medium=ios_app")
        XCTAssertEqual(a, "reddit:abc123")
        XCTAssertEqual(key("https://old.reddit.com/r/SUB_A/comments/abc123/"), a)
        XCTAssertEqual(key("https://redd.it/abc123"), a)
        XCTAssertNotEqual(key("https://www.reddit.com/r/SUB_A/comments/xyz789/"), a)
    }

    func testXPostFormsMatch() {
        let a = key("https://x.com/USER_A/status/1234567890?s=20&t=abc")
        XCTAssertEqual(a, "x:1234567890")
        XCTAssertEqual(key("https://twitter.com/USER_A/status/1234567890/photo/1"), a)
        XCTAssertEqual(key("https://mobile.twitter.com/USER_A/status/1234567890"), a)
    }

    func testRedGIFsWatchAndFileMatch() {
        let a = key("https://www.redgifs.com/watch/SomeClipId")
        XCTAssertEqual(a, "redgifs:someclipid")
        XCTAssertEqual(key("https://media.redgifs.com/SomeClipId-mobile.mp4"), a)
        XCTAssertEqual(key("https://www.redgifs.com/ifr/someclipid"), a)
    }

    func testPlainLinksDropTrackingFragmentAndSlash() {
        let a = key("https://www.example.com/path/file.gif/?utm_campaign=x&fbclid=y#top")
        XCTAssertEqual(a, "https://example.com/path/file.gif")
        XCTAssertEqual(key("https://example.com/path/file.gif"), a)
        XCTAssertNotEqual(key("https://example.com/path/other.gif"), a)
    }

    func testRealQueryParametersStay() {
        XCTAssertEqual(key("https://example.com/view?id=7&utm_source=a"), "https://example.com/view?id=7")
        XCTAssertNotEqual(key("https://example.com/view?id=7"), key("https://example.com/view?id=8"))
    }
}

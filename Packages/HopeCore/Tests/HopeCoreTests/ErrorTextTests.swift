import XCTest
@testable import HopeCore

final class ErrorTextTests: XCTestCase {
    func testComposeAndSplit() {
        let text = ErrorText.compose("She couldn't answer.", detail: "SYSTEM_A")
        XCTAssertEqual(ErrorText.split(text).plain, "She couldn't answer.")
        XCTAssertEqual(ErrorText.split(text).detail, "SYSTEM_A")
    }

    func testPlainOnly() {
        XCTAssertEqual(ErrorText.compose("PLAIN_A", detail: nil), "PLAIN_A")
        XCTAssertEqual(ErrorText.split("PLAIN_A").plain, "PLAIN_A")
        XCTAssertNil(ErrorText.split("PLAIN_A").detail)
        XCTAssertNil(ErrorText.split(ErrorText.compose("PLAIN_A", detail: "")).detail)
    }

    func testWhereNamesHerPage() {
        XCTAssertTrue(Where.herVoice.hasPrefix(Where.herPage))
        XCTAssertTrue(Where.nightMode.hasPrefix(Where.herPage))
    }
}

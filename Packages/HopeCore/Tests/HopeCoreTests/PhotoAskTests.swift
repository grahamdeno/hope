import XCTest
@testable import HopeCore

final class PhotoAskTests: XCTestCase {
    func testArmedEmptySendAsksForAnyPhoto() {
        XCTAssertEqual(PhotoAsk.outgoing("   ", armed: true), PhotoAsk.plainRequest)
        XCTAssertNil(PhotoAsk.outgoing("  ", armed: false))
    }

    func testTypedWordsAreSentAsIs() {
        XCTAssertEqual(PhotoAsk.outgoing(" FACT_A ", armed: true), "FACT_A")
        XCTAssertEqual(PhotoAsk.outgoing("FACT_A", armed: false), "FACT_A")
    }

    func testRequestFallsBackToPlainRequest() {
        XCTAssertEqual(PhotoAsk.request(""), PhotoAsk.plainRequest)
        XCTAssertEqual(PhotoAsk.request("FACT_A"), "FACT_A")
    }

    func testWordsOnlyInstructionForbidsPhotos() {
        XCTAssertTrue(PhotoAsk.wordsOnlyInstruction.contains("not sending a photo"))
    }
}

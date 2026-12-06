import XCTest
@testable import HopeCore

final class CallSlidesTests: XCTestCase {
    func testSourcesInOrder() {
        XCTAssertEqual(CallSlides.Source.allCases.map(\.title), ["Her", "Moments", "NSFW", "Found"])
    }

    func testIntimateWords() {
        // Uses the shared word list itself, so no such words are written in tests.
        let word = ChildrenGuard.sexualTerms[0]
        XCTAssertTrue(CallSlides.looksIntimate(["PLACE_A, " + word, nil]))
        XCTAssertTrue(CallSlides.looksIntimate([nil, word.uppercased() + " by PLACE_B"]))
        XCTAssertFalse(CallSlides.looksIntimate(["PLACE_A at noon, red dress", "smiling"]))
        XCTAssertFalse(CallSlides.looksIntimate([nil, nil]))
    }

    func testFlickSteps() {
        XCTAssertEqual(CallSlides.step(translation: -80, predicted: -200), 1)
        XCTAssertEqual(CallSlides.step(translation: 90, predicted: 120), -1)
        XCTAssertEqual(CallSlides.step(translation: -10, predicted: -15), 0)
        // A quick short flick still counts when its predicted end goes far enough.
        XCTAssertEqual(CallSlides.step(translation: -30, predicted: -150), 1)
    }

    func testLockTarget() {
        let center = CallSlides.lockCenter(width: 400, height: 800)
        XCTAssertTrue(CallSlides.isOverLock(x: center.x, y: center.y, width: 400, height: 800))
        XCTAssertTrue(CallSlides.isOverLock(x: center.x + 40, y: center.y, width: 400, height: 800))
        XCTAssertFalse(CallSlides.isOverLock(x: 50, y: 400, width: 400, height: 800))
    }

    func testHeatAndWrap() {
        XCTAssertEqual(CallSlides.heatMode(.fair), .full)
        XCTAssertEqual(CallSlides.heatMode(.serious), .photosOnly)
        XCTAssertEqual(CallSlides.heatMode(.critical), .still)
        XCTAssertEqual(CallSlides.wrap(-1, count: 5), 4)
        XCTAssertEqual(CallSlides.wrap(5, count: 5), 0)
        XCTAssertEqual(CallSlides.wrap(3, count: 0), 0)
    }
}

import XCTest
@testable import HopeCore

final class FreeCaptionTests: XCTestCase {
    func testDragMovesByShareOfFrameAndStaysOnIt() {
        let moved = FreeCaption.start.moved(dx: -100, dy: -390, width: 400, height: 780)
        XCTAssertEqual(moved.centerX, 0.25, accuracy: 0.0001)
        XCTAssertEqual(moved.centerY, 0.28, accuracy: 0.0001)
        let far = FreeCaption.start.moved(dx: 5000, dy: 5000, width: 400, height: 780)
        XCTAssertEqual(far.centerX, 1)
        XCTAssertEqual(far.centerY, 1)
    }

    func testPinchIsClamped() {
        XCTAssertEqual(FreeCaption.start.scaled(by: 10).scale, FreeCaption.scaleRange.upperBound)
        XCTAssertEqual(FreeCaption.start.scaled(by: 0.01).scale, FreeCaption.scaleRange.lowerBound)
        XCTAssertEqual(FreeCaption.start.scaled(by: 1.5).scale, 1.5, accuracy: 0.0001)
    }

    func testRectStaysWholeOnTheCanvas() {
        let canvas = CGSize(width: 1000, height: 2000)
        let corner = FreeCaption(centerX: 1, centerY: 0, scale: 1)
        let rect = corner.rect(canvas: canvas, textSize: CGSize(width: 400, height: 100))
        XCTAssertEqual(rect, CGRect(x: 600, y: 0, width: 400, height: 100))
        let middle = FreeCaption(centerX: 0.5, centerY: 0.5, scale: 1).rect(canvas: canvas, textSize: CGSize(width: 400, height: 100))
        XCTAssertEqual(middle, CGRect(x: 300, y: 950, width: 400, height: 100))
    }

    func testFontSizeFollowsScaleAndWidth() {
        let base = FreeCaption.start.fontSize(width: 1000, text: "one two")
        XCTAssertEqual(FreeCaption.start.scaled(by: 2).fontSize(width: 1000, text: "one two"), base * 2, accuracy: 0.001)
        XCTAssertEqual(FreeCaption.start.fontSize(width: 500, text: "one two"), base / 2, accuracy: 0.001)
    }

    func testSplitUsesTypedLineBreak() {
        let parts = FreeCaption.split("WORD_A WORD_B\nWORD_C WORD_D WORD_E")
        XCTAssertEqual(parts.top, "WORD_A WORD_B")
        XCTAssertEqual(parts.bottom, "WORD_C WORD_D WORD_E")
    }

    func testSplitPrefersPunctuationNearTheMiddle() {
        let parts = FreeCaption.split("one two three four, five six seven")
        XCTAssertEqual(parts.top, "one two three four,")
        XCTAssertEqual(parts.bottom, "five six seven")
    }

    func testSplitWithoutPunctuationBreaksNearTheMiddle() {
        let parts = FreeCaption.split("aaaa bbbb cccc dddd")
        XCTAssertEqual(parts.top, "aaaa bbbb")
        XCTAssertEqual(parts.bottom, "cccc dddd")
    }

    func testOneWordStaysOnTop() {
        let parts = FreeCaption.split("  single ")
        XCTAssertEqual(parts.top, "single")
        XCTAssertEqual(parts.bottom, "")
    }
}

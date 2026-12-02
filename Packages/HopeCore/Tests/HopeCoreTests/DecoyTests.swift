import XCTest
@testable import HopeCore

/// The decoy chat's secret pattern and its canned replies.
final class DecoyPatternTests: XCTestCase {
    private func p(_ x: Double, _ y: Double) -> DecoyPattern.Point { .init(x: x, y: y) }

    func testCentresMapToTheirCells() {
        for cell in 0...8 {
            XCTAssertEqual(DecoyPattern.cell(at: DecoyPattern.center(of: cell)), cell)
        }
    }

    func testPointsBetweenCellsHitNothing() {
        XCTAssertNil(DecoyPattern.cell(at: p(1.0 / 3, 1.0 / 3)))
        XCTAssertNil(DecoyPattern.cell(at: p(0.0, 0.0)))
        XCTAssertNil(DecoyPattern.cell(at: p(-0.1, 0.5)))
        XCTAssertNil(DecoyPattern.cell(at: p(.nan, 0.5)))
    }

    func testStrokeCollectsCellsInOrderOnce() {
        // An L: down the left column, then along the bottom row, then back over the first cell.
        let stroke = [p(1.0 / 6, 1.0 / 6), p(1.0 / 6, 5.0 / 6), p(5.0 / 6, 5.0 / 6), p(1.0 / 6, 1.0 / 6)]
        let cells = DecoyPattern.cells(from: stroke)
        XCTAssertEqual(Array(cells.prefix(5)), [0, 3, 6, 7, 8])
        XCTAssertEqual(Set(cells).count, cells.count)
    }

    func testFastStrokeIsFilledIn() {
        // Only two samples, far apart: the middle cell is still picked up.
        XCTAssertEqual(DecoyPattern.cells(from: [p(1.0 / 6, 0.5), p(5.0 / 6, 0.5)]), [3, 4, 5])
    }

    func testSameStrokeOnDifferentScreenSizesGivesSameCells() {
        let a = [p(0.17, 0.16), p(0.5, 0.5), p(0.83, 0.84), p(0.83, 0.5)]
        let b = a.map { p($0.x * 0.98 + 0.01, $0.y * 1.01 - 0.005) }
        XCTAssertEqual(DecoyPattern.cells(from: a), DecoyPattern.cells(from: b))
    }

    func testScrollLikeStrokeIsTooShort() {
        let scroll = [p(0.5, 0.9), p(0.5, 0.1)]
        let cells = DecoyPattern.cells(from: scroll)
        XCTAssertEqual(cells, [7, 4, 1])
        XCTAssertFalse(DecoyPattern.isUsable(cells))
    }

    func testUsableAndEncode() {
        XCTAssertTrue(DecoyPattern.isUsable([0, 3, 6, 7]))
        XCTAssertFalse(DecoyPattern.isUsable([0, 3, 6]))
        XCTAssertFalse(DecoyPattern.isUsable([0, 3, 0, 7]))
        XCTAssertFalse(DecoyPattern.isUsable([0, 3, 6, 9]))
        XCTAssertEqual(DecoyPattern.encode([0, 3, 6, 7]), "0-3-6-7")
    }
}

final class DecoyChatTests: XCTestCase {
    func testRepliesIgnoreTheWords() {
        for turn in 0..<30 {
            XCTAssertEqual(DecoyChat.reply(to: "what's for dinner", turn: turn),
                           DecoyChat.reply(to: "NAME_A FACT_A", turn: turn))
            XCTAssertEqual(DecoyChat.reply(to: "where is it?", turn: turn),
                           DecoyChat.reply(to: "show me FACT_A?", turn: turn))
        }
    }

    func testRepliesComeFromTheCannedList() {
        let all = Set(DecoyChat.allReplies)
        for turn in -3..<40 {
            XCTAssertTrue(all.contains(DecoyChat.reply(to: "hi", turn: turn)))
            XCTAssertTrue(all.contains(DecoyChat.reply(to: "hi?", turn: turn)))
        }
    }

    func testQuestionsGetAnswerStyleReplies() {
        XCTAssertTrue(DecoyChat.answers.contains(DecoyChat.reply(to: "  ok? ", turn: 2)))
        XCTAssertTrue(DecoyChat.general.contains(DecoyChat.reply(to: "ok", turn: 2)))
    }

    func testReplyDelayIsShort() {
        for turn in -2..<10 {
            let d = DecoyChat.replyDelay(turn: turn)
            XCTAssertGreaterThanOrEqual(d, 1)
            XCTAssertLessThan(d, 3)
        }
    }

    func testOpeningIsNonEmpty() {
        XCTAssertFalse(DecoyChat.opening.isEmpty)
        XCTAssertTrue(DecoyChat.opening.contains { $0.fromMe })
        XCTAssertTrue(DecoyChat.opening.contains { !$0.fromMe })
    }
}

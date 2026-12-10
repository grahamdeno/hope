import XCTest
@testable import HopeCore

final class DayReviewTests: XCTestCase {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testNextBegin() {
        XCTAssertEqual(DayReview.nextBegin(now: date(9, 22), calendar: calendar), date(10, 1))
        XCTAssertEqual(DayReview.nextBegin(now: date(10, 0, 30), calendar: calendar), date(10, 1))
        XCTAssertEqual(DayReview.nextBegin(now: date(10, 3), calendar: calendar), date(11, 1))
        XCTAssertTrue(DayReview.inNightWindow(date(10, 2), calendar: calendar))
        XCTAssertFalse(DayReview.inNightWindow(date(10, 9), calendar: calendar))
    }

    func testToReviewAndWorth() {
        let lines = (0..<6).map { DayReview.Line(fromHim: $0 % 2 == 0, text: "TEXT_\($0)", date: date(9, 10 + $0)) }
        let after = DayReview.toReview(lines, reviewedThrough: date(9, 11), now: date(10, 2))
        XCTAssertEqual(after.map(\.text), ["TEXT_2", "TEXT_3", "TEXT_4", "TEXT_5"])
        XCTAssertFalse(DayReview.worthReviewing(after))
        XCTAssertTrue(DayReview.worthReviewing(lines + lines))
        // Never further back than lookBack.
        XCTAssertTrue(DayReview.toReview(lines, reviewedThrough: nil, now: date(12, 2)).isEmpty)
    }

    func testPartsSplitAndKeepNewest() {
        let long = String(repeating: "WORD ", count: 200)
        let lines = (0..<200).map { DayReview.Line(fromHim: true, text: long, date: date(9, 8).addingTimeInterval(Double($0) * 60)) }
        let parts = DayReview.parts(lines, userName: "NAME_A", calendar: calendar)
        XCTAssertEqual(parts.count, DayReview.maxParts)
        XCTAssertEqual(parts.last?.spokenOn, lines.last?.date)
        XCTAssertTrue(parts[0].text.contains("NAME_A: "))
        XCTAssertTrue(parts[0].text.contains("…"))
    }

    func testAskAfter() {
        let spoken = date(9, 21)
        XCTAssertEqual(DayReview.askAfter("tomorrow", spokenOn: spoken, calendar: calendar), date(10, 12))
        XCTAssertEqual(DayReview.askAfter(nil, spokenOn: spoken, calendar: calendar), date(10, 8))
        XCTAssertEqual(DayReview.askAfter("today", spokenOn: date(9, 9), calendar: calendar), date(9, 18))
        // Same day but late: at least two hours later.
        XCTAssertEqual(DayReview.askAfter("tonight", spokenOn: date(9, 17), calendar: calendar), date(9, 19))
    }

    func testDueAndExpired() {
        let now = date(10, 13)
        let a = DayReview.FollowUp(text: "FACT_A", askAfter: date(10, 12))
        let b = DayReview.FollowUp(text: "FACT_B", askAfter: date(11, 12))
        let c = DayReview.FollowUp(text: "FACT_C", askAfter: date(10, 8), askedAt: date(10, 9))
        let old = DayReview.FollowUp(text: "FACT_D", askAfter: date(1, 12))
        XCTAssertEqual(DayReview.dueFollowUp([a, b, c, old], now: now)?.id, a.id)
        XCTAssertNil(DayReview.dueFollowUp([b, c], now: now))
        XCTAssertEqual(DayReview.expired([a, b, c, old], now: now), [old.id])
        XCTAssertEqual(DayReview.expired([c], now: date(20, 9)), [c.id])
    }

    func testParseAskAndIdea() {
        let reply = """
        - ASK | 4 | FACT_A | replaces - | after tomorrow
        - IDEA | 3 | FACT_B | replaces 2
        - ASK | 3 | FACT_C | after: Friday
        """
        let parsed = MemoryRanking.parse(reply)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].item.kind, .followUp)
        XCTAssertEqual(parsed[0].after, "tomorrow")
        XCTAssertNil(parsed[0].replaces)
        XCTAssertEqual(parsed[1].item.kind, .idea)
        XCTAssertEqual(parsed[1].replaces, 2)
        XCTAssertNil(parsed[1].after)
        XCTAssertEqual(parsed[2].after, "Friday")
        XCTAssertFalse(MemoryKind.followUp.inMemoryBlock)
        XCTAssertTrue(MemoryKind.idea.inMemoryBlock)
    }

    func testInstructionHasTranscriptAndRules() {
        let text = DayReview.instruction(part: "PART_TEXT", index: 1, of: 3, known: [MemoryItem(text: "FACT_A")], userName: "NAME_A")
        XCTAssertTrue(text.contains("part 2 of 3"))
        XCTAssertTrue(text.contains("PART_TEXT"))
        XCTAssertTrue(text.contains("1. [HIM] FACT_A"))
        XCTAssertTrue(text.contains("ASK"))
    }
}

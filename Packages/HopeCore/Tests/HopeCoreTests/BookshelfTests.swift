import XCTest
@testable import HopeCore

final class BookshelfTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        c.firstWeekday = 2
        return c
    }()

    private func day(_ d: Int, hour: Int = 21) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: d, hour: hour))!
    }

    func testAddCapsAndKeysByDay() {
        var log = ReadingLog()
        log.add(600, at: day(7), calendar: calendar)
        log.add(-50, at: day(7), calendar: calendar)
        log.add(10 * 3600, at: day(6), calendar: calendar)
        XCTAssertEqual(log.minutes(on: day(7, hour: 8), calendar: calendar), 10, accuracy: 0.001)
        XCTAssertEqual(log.minutes(on: day(6), calendar: calendar), 180, accuracy: 0.001)
        XCTAssertEqual(ReadingLog.key(day(7), calendar: calendar), "2026-12-07")
    }

    func testStreakCountsBackFromTonightOrLastNight() {
        var log = ReadingLog()
        for d in 3...6 { log.add(6 * 60, at: day(d), calendar: calendar) }
        log.add(2 * 60, at: day(2), calendar: calendar) // too short to count
        // Nothing yet tonight: last night's run still shows.
        XCTAssertEqual(log.streak(today: day(7), calendar: calendar), 4)
        log.add(5 * 60, at: day(7), calendar: calendar)
        XCTAssertEqual(log.streak(today: day(7), calendar: calendar), 5)
        // A missed night breaks it.
        XCTAssertEqual(log.streak(today: day(9), calendar: calendar), 0)
    }

    func testWeekHasSevenDaysFromFirstWeekday() {
        var log = ReadingLog()
        log.add(1200, at: day(8), calendar: calendar)
        let week = log.week(today: day(9), calendar: calendar)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(ReadingLog.key(week[0].date, calendar: calendar), "2026-12-07")
        XCTAssertEqual(week[1].minutes, 20, accuracy: 0.001)
    }

    func testOldDaysAreDropped() {
        var log = ReadingLog()
        log.add(600, at: calendar.date(byAdding: .day, value: -200, to: day(7))!, calendar: calendar)
        log.add(600, at: day(7), calendar: calendar)
        XCTAssertEqual(log.seconds.count, 1)
    }

    func testShelfNamesAndToggle() {
        XCTAssertNil(BookShelf.cleanName("   \n "))
        XCTAssertEqual(BookShelf.cleanName("  NAME_A\nNAME_B "), "NAME_A NAME_B")
        XCTAssertEqual(BookShelf.cleanName(String(repeating: "x", count: 90))?.count, BookShelf.nameLimit)
        var shelf = BookShelf(name: "NAME_A")
        let a = UUID(), b = UUID()
        shelf.toggle(a)
        shelf.toggle(b)
        XCTAssertEqual(shelf.items, [b, a])
        shelf.toggle(a)
        XCTAssertFalse(shelf.holds(a))
        XCTAssertTrue(shelf.holds(b))
    }

    func testProgress() {
        XCTAssertEqual(ShelfProgress.fraction(read: 0, total: 100), 0)
        XCTAssertEqual(ShelfProgress.fraction(read: 97, total: 100), 1)
        XCTAssertEqual(ShelfProgress.fraction(read: 200, total: 100), 1)
        XCTAssertEqual(ShelfProgress.percent(0.384), "38%")
        XCTAssertEqual(ShelfProgress.wordsLeft(words: 1000, fraction: 0.25), 750)
    }

    func testPromptsAndClean() {
        let nudge = ShelfPrompts.nudge(title: "TITLE_A", author: "", passage: "WORD_A")
        XCTAssertTrue(nudge.contains("TITLE_A"))
        XCTAssertTrue(nudge.contains("WORD_A"))
        XCTAssertFalse(nudge.contains(" by "))
        XCTAssertTrue(ShelfPrompts.recap(title: "TITLE_A", author: "NAME_A", passage: "").contains("by NAME_A"))
        XCTAssertEqual(ShelfPrompts.clean("  \"WORD_A one.\"\n\nWORD_B "), "WORD_A one. WORD_B")
        XCTAssertNil(ShelfPrompts.clean(" \"\" "))
        let long = String(repeating: "word ", count: 40) + "end. " + String(repeating: "more ", count: 60)
        let cut = ShelfPrompts.clean(long, maxCharacters: 220)!
        XCTAssertTrue(cut.hasSuffix("end."))
    }
}

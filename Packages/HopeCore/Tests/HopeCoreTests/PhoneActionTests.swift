import XCTest
@testable import HopeCore

final class PhoneActionTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 13))! }

    func testReminderWithTime() {
        let (text, action) = PhoneAction.extract("Done, tap to confirm.\n[reminder: TASK_A | 2026-12-06 15:00]", now: now, calendar: cal)
        XCTAssertEqual(text, "Done, tap to confirm.")
        XCTAssertEqual(action?.kind, .reminder)
        XCTAssertEqual(action?.title, "TASK_A")
        XCTAssertEqual(action?.allDay, false)
        XCTAssertEqual(action?.date, cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 15)))
        XCTAssertEqual(action?.status, .proposed)
    }

    func testReminderWithoutDateAndDayOnly() {
        XCTAssertNil(PhoneAction.extract("[reminder: TASK_A]", now: now, calendar: cal).action?.date)
        XCTAssertEqual(PhoneAction.extract("[reminder: TASK_A]", now: now, calendar: cal).action?.title, "TASK_A")
        let day = PhoneAction.extract("[reminder: TASK_A | 2026-12-07]", now: now, calendar: cal).action
        XCTAssertEqual(day?.allDay, true)
    }

    func testEventDurationAndAllDay() {
        let event = PhoneAction.extract("ok [event: EVENT_A | 2026-12-06 19:30 | 90 minutes]", now: now, calendar: cal).action
        XCTAssertEqual(event?.kind, .event)
        XCTAssertEqual(event?.minutes, 90)
        XCTAssertEqual(event?.whenText(calendar: cal), "Sun, Dec 6, 7:30 PM (90 min)")
        let allDay = PhoneAction.extract("[event: EVENT_A | 2026-12-08]", now: now, calendar: cal).action
        XCTAssertEqual(allDay?.allDay, true)
        XCTAssertEqual(allDay?.minutes, 60)
    }

    func testRejectsBadOrPastOrEmpty() {
        XCTAssertNil(PhoneAction.extract("[event: EVENT_A]", now: now, calendar: cal).action)
        XCTAssertNil(PhoneAction.extract("[event: EVENT_A | someday]", now: now, calendar: cal).action)
        XCTAssertNil(PhoneAction.extract("[event: EVENT_A | 2026-12-01 10:00]", now: now, calendar: cal).action)
        XCTAssertNil(PhoneAction.extract("[reminder:  | 2026-12-06 10:00]", now: now, calendar: cal).action)
        // The line is removed from what he sees even when it's not valid.
        XCTAssertEqual(PhoneAction.extract("hi [event: EVENT_A | someday]", now: now, calendar: cal).text, "hi")
    }

    func testStripHidesLineAndFirstWins() {
        XCTAssertEqual(PhoneAction.strip("text\n[event: EVENT_A | 2026-12-06 10:00"), "text")
        let (_, action) = PhoneAction.extract("[reminder: TASK_A] [reminder: TASK_B]", now: now, calendar: cal)
        XCTAssertEqual(action?.title, "TASK_A")
        XCTAssertEqual(PhoneAction.strip("no markers here"), "no markers here")
    }

    func testCodableRoundTrip() throws {
        var action = PhoneAction(kind: .event, title: "EVENT_A", date: now, allDay: false, minutes: 30)
        action.status = .added
        let back = try JSONDecoder().decode(PhoneAction.self, from: JSONEncoder().encode(action))
        XCTAssertEqual(back, action)
    }

    func testInstructionOnlyWhenEnabled() {
        var builder = PromptBuilder(contextTokens: 4096)
        let profile = PersonaProfile()
        XCTAssertFalse(builder.systemPrompt(for: profile).contains("[reminder:"))
        builder.phoneActionsEnabled = true
        XCTAssertTrue(builder.systemPrompt(for: profile).contains("[reminder:"))
    }
}

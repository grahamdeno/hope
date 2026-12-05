import XCTest
@testable import HopeCore

final class WorldContextTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testCalendarLineTodayTomorrowAndCap() {
        let now = date(5, 9)
        let events = [
            WorldContext.Event(title: "EVENT_B", start: date(6, 19), end: date(6, 21), allDay: false),
            WorldContext.Event(title: "EVENT_A", start: date(5, 15), end: date(5, 16), allDay: false),
            WorldContext.Event(title: "EVENT_C", start: date(6, 20), end: date(6, 21), allDay: false),
            WorldContext.Event(title: "EVENT_D", start: date(6, 21), end: date(6, 22), allDay: false),
        ]
        let line = WorldContext.calendarLine(events, now: now, intimate: false, calendar: cal)
        XCTAssertEqual(line, "His calendar: EVENT_A today 3:00 PM; EVENT_B tomorrow 7:00 PM; EVENT_C tomorrow 8:00 PM.")
    }

    func testCalendarSkipsPastAndFarEventsAndMarksNow() {
        let now = date(5, 9)
        let events = [
            WorldContext.Event(title: "PAST", start: date(5, 6), end: date(5, 7), allDay: false),
            WorldContext.Event(title: "FAR", start: date(9, 9), end: date(9, 10), allDay: false),
            WorldContext.Event(title: "NOW_A", start: date(5, 8), end: date(5, 10), allDay: false),
            WorldContext.Event(title: "DAY_A", start: date(5, 0), end: date(6, 0), allDay: true),
        ]
        let line = WorldContext.calendarLine(events, now: now, intimate: false, calendar: cal)
        XCTAssertEqual(line, "His calendar: DAY_A today (all day); NOW_A (happening now).")
        XCTAssertNil(WorldContext.calendarLine([events[0], events[1]], now: now, intimate: false, calendar: cal))
    }

    func testCalendarTitleIsShortened() {
        let now = date(5, 9)
        let long = String(repeating: "x", count: 80)
        let line = WorldContext.calendarLine([.init(title: long, start: date(5, 12), end: date(5, 13), allDay: false)],
                                             now: now, intimate: false, calendar: cal)!
        XCTAssertLessThan(line.count, 80)
        XCTAssertTrue(line.contains("…"))
    }

    func testCalendarDropsFamilyTitlesWhileIntimate() {
        let now = date(5, 9)
        let events: [WorldContext.Event] = [.init(title: "pick up his son", start: date(5, 12), end: date(5, 13), allDay: false)]
        XCTAssertNotNil(WorldContext.calendarLine(events, now: now, intimate: false, calendar: cal))
        XCTAssertNil(WorldContext.calendarLine(events, now: now, intimate: true, calendar: cal))
    }

    func testBatteryOnlyWhenWorthSaying() {
        XCTAssertNil(WorldContext.batteryLine(level: 0.8, state: .unplugged))
        XCTAssertEqual(WorldContext.batteryLine(level: 0.15, state: .unplugged), "His phone battery is low (15%).")
        XCTAssertEqual(WorldContext.batteryLine(level: 0.5, state: .charging), "His phone is charging (50%).")
        XCTAssertNil(WorldContext.batteryLine(level: 1, state: .full))
        XCTAssertNil(WorldContext.batteryLine(level: nil, state: .unknown))
    }

    func testWeatherLineUnitsAndStaleness() {
        let now = date(5, 9)
        let w = WorldContext.Weather(condition: "Light Rain", temperatureC: 9, highC: 11, lowC: 5, precipitationChance: 0.7, fetchedAt: now)
        XCTAssertEqual(WorldContext.weatherLine(w, now: now, fahrenheit: true),
                       "Weather where he is: Light Rain, 48°F (high 52°F, low 41°F, 70% chance of rain or snow).")
        XCTAssertEqual(WorldContext.weatherLine(w, now: now, fahrenheit: false),
                       "Weather where he is: Light Rain, 9°C (high 11°C, low 5°C, 70% chance of rain or snow).")
        XCTAssertNil(WorldContext.weatherLine(w, now: now.addingTimeInterval(4 * 3600), fahrenheit: true))
        XCTAssertNil(WorldContext.weatherLine(nil, now: now, fahrenheit: true))
        let dry = WorldContext.Weather(condition: "Clear", temperatureC: 20, highC: nil, lowC: nil, precipitationChance: 0.1, fetchedAt: now)
        XCTAssertEqual(WorldContext.weatherLine(dry, now: now, fahrenheit: false), "Weather where he is: Clear, 20°C.")
    }

    func testNoteLinesHintOnlyWithContent() {
        XCTAssertEqual(WorldContext.noteLines(calendar: nil, battery: nil, weather: nil), [])
        let lines = WorldContext.noteLines(calendar: "CAL", battery: nil, weather: "WX")
        XCTAssertEqual(lines, [WorldContext.hint, "WX", "CAL"])
    }

    func testCoarseRoundsToAboutElevenKilometres() {
        XCTAssertEqual(WorldContext.coarse(38.8977), 38.9, accuracy: 1e-9)
        XCTAssertEqual(WorldContext.coarse(-77.0365), -77.0, accuracy: 1e-9)
    }

    func testContextFitsTheNoteBudget() {
        let lines = WorldContext.noteLines(calendar: "His calendar: " + Array(repeating: String(repeating: "x", count: 40) + " tomorrow 7:00 PM", count: 3).joined(separator: "; "),
                                           battery: "His phone battery is low (15%).",
                                           weather: "Weather where he is: Mostly Cloudy, 48°F (high 52°F, low 41°F, 70% chance of rain or snow).")
        XCTAssertLessThan(PromptBuilder.estimateTokens(lines.joined(separator: "\n")), 160)
    }
}

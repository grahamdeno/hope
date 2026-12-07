import XCTest
@testable import HopeCore

final class DailyContextTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    private func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    func testSunTimesForWashingtonInDecember() throws {
        let day = utc("2026-12-05T17:00:00Z")
        let times = try XCTUnwrap(DailyContext.sunTimes(on: day, latitude: 38.9, longitude: -77.0, calendar: cal))
        // About 7:11 AM and 4:46 PM Eastern.
        XCTAssertEqual(times.rise.timeIntervalSince1970, utc("2026-12-05T12:11:00Z").timeIntervalSince1970, accuracy: 5 * 60)
        XCTAssertEqual(times.set.timeIntervalSince1970, utc("2026-12-05T21:46:00Z").timeIntervalSince1970, accuracy: 5 * 60)
    }

    func testSunLineOnlyNearSunriseOrSunset() {
        let rise = utc("2026-12-05T12:11:00Z"), set = utc("2026-12-05T21:46:00Z")
        XCTAssertEqual(DailyContext.sunLine(rise: rise, set: set, now: utc("2026-12-05T19:00:00Z"), calendar: cal), "The sun sets at 4:46 PM.")
        XCTAssertNil(DailyContext.sunLine(rise: rise, set: set, now: utc("2026-12-05T15:00:00Z"), calendar: cal))
        XCTAssertNotNil(DailyContext.sunLine(rise: rise, set: set, now: utc("2026-12-05T22:30:00Z"), calendar: cal))
        XCTAssertNil(DailyContext.sunLine(rise: nil, set: nil, now: rise, calendar: cal))
    }

    func testMoonPhaseAndLine() {
        XCTAssertEqual(DailyContext.moonPhase(utc("2026-12-24T01:28:00Z")), 0.5, accuracy: 0.03)
        XCTAssertEqual(DailyContext.moonLine(utc("2026-12-24T01:28:00Z")), "There's a full moon tonight.")
        XCTAssertNotNil(DailyContext.moonLine(utc("2026-12-09T00:52:00Z")))
        XCTAssertNil(DailyContext.moonLine(utc("2026-12-16T00:00:00Z")))
    }

    func testHolidayLine() {
        let holidays = [
            DailyContext.Holiday(date: "2026-12-25", localName: "Christmas Day", name: "Christmas Day", global: true),
            DailyContext.Holiday(date: "2026-12-24", localName: "STATE_DAY", name: "STATE_DAY", global: false),
        ]
        XCTAssertEqual(DailyContext.holidayLine(holidays, now: utc("2026-12-22T15:00:00Z"), calendar: cal), "Christmas Day is in 3 days.")
        XCTAssertEqual(DailyContext.holidayLine(holidays, now: utc("2026-12-24T15:00:00Z"), calendar: cal), "Tomorrow is Christmas Day.")
        XCTAssertEqual(DailyContext.holidayLine(holidays, now: utc("2026-12-25T15:00:00Z"), calendar: cal), "Today is Christmas Day (a public holiday).")
        XCTAssertNil(DailyContext.holidayLine(holidays, now: utc("2026-12-10T15:00:00Z"), calendar: cal))
    }

    func testOnThisDayKeepsEveryEventWithAYear() throws {
        let json = """
        {"selected": [
          {"text": "A battle is fought near TOWN_A.", "year": 1900, "pages": []},
          {"text": "No year here."}
        ]}
        """
        let feed = try JSONDecoder().decode(DailyContext.OnThisDay.self, from: Data(json.utf8))
        let event = DailyContext.pick(feed, now: utc("2026-12-05T15:00:00Z"), calendar: cal)
        XCTAssertEqual(DailyContext.onThisDayLine(event), "On this day in 1900: A battle is fought near TOWN_A.")
        XCTAssertNotNil(DailyContext.pick(.init(selected: [.init(text: "A war begins.", year: 1914)]), now: Date(), calendar: cal))
        XCTAssertNil(DailyContext.pick(.init(selected: [.init(text: "No year here.", year: nil)]), now: Date(), calendar: cal))
    }

    func testAirQualityOnlyWhenPoor() {
        XCTAssertNil(DailyContext.airQualityLine(usAQI: 42))
        XCTAssertEqual(DailyContext.airQualityLine(usAQI: 130), "Air quality where he is is poor (AQI 130).")
        XCTAssertEqual(DailyContext.airQualityLine(usAQI: 220), "Air quality where he is is very unhealthy (AQI 220).")
    }

    func testBookSearchAndReadingLine() throws {
        let json = """
        {"numFound": 2, "docs": [
          {"key": "/works/OL1W", "title": "TITLE_A", "author_name": ["AUTHOR_A", "AUTHOR_B"], "first_publish_year": 1925, "cover_i": 123},
          {"key": "/works/OL2W"}
        ]}
        """
        let books = try JSONDecoder().decode(DailyContext.BookSearch.self, from: Data(json.utf8)).books
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(books[0].coverID, 123)
        XCTAssertEqual(DailyContext.readingLine(books[0]), "He's reading TITLE_A by AUTHOR_A.")
        XCTAssertNil(DailyContext.readingLine(nil))
    }

    func testWeatherExtras() {
        let now = utc("2026-12-05T18:00:00Z")
        let w = WorldContext.Weather(condition: "Clear", temperatureC: 10, highC: nil, lowC: nil, precipitationChance: nil, fetchedAt: now,
                                     feelsLikeC: 5, uvIndex: 7, rainFrom: utc("2026-12-05T21:00:00Z"))
        XCTAssertEqual(WorldContext.weatherLine(w, now: now, fahrenheit: true, calendar: cal),
                       "Weather where he is: Clear, 50°F, feels like 41°F, UV 7 (high), rain likely from 4 PM.")
    }
}

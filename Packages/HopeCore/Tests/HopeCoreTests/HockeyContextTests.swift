import XCTest
@testable import HopeCore

final class HockeyContextTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    // Dec 5, 2026, 1 PM Eastern = 18:00Z.
    private let now = ISO8601DateFormatter().date(from: "2026-12-05T18:00:00Z")!

    private func game(_ start: String, _ state: String, home: String, away: String, homeScore: Int? = nil, awayScore: Int? = nil,
                      period: String? = nil, recap: String? = nil) -> HockeyContext.Game {
        .init(id: 1, startTimeUTC: start, gameState: state,
              homeTeam: .init(abbrev: home, commonName: home == "WSH" ? "Capitals" : "Rangers", score: homeScore),
              awayTeam: .init(abbrev: away, commonName: away == "WSH" ? "Capitals" : "Rangers", score: awayScore),
              gameOutcome: period.map { .init(lastPeriodType: $0) }, threeMinRecap: recap)
    }

    func testDecodesLenientJSON() throws {
        let json = """
        {"previousSeason": 20252026, "games": [
          {"id": 2026020400, "startTimeUTC": "2026-12-05T00:00:00Z", "gameState": "OFF",
           "homeTeam": {"abbrev": "WSH", "commonName": {"default": "Capitals"}, "score": 4, "logo": "x"},
           "awayTeam": {"abbrev": "NYR", "commonName": {"default": "Rangers"}, "score": 2},
           "gameOutcome": {"lastPeriodType": "OT"}, "threeMinRecap": "/video/recap-x", "extra": [1, 2]},
          {"id": 2026020410, "gameState": "FUT"}
        ]}
        """
        let schedule = try JSONDecoder().decode(HockeyContext.Schedule.self, from: Data(json.utf8))
        XCTAssertEqual(schedule.games?.count, 2)
        XCTAssertEqual(HockeyContext.resultText(schedule.games![0]), "Capitals beat the Rangers 4-2 (OT)")
        XCTAssertEqual(schedule.games![0].highlightsPath, "/video/recap-x")
    }

    func testNoteLineWithResultAndNextGame() {
        let games = [
            game("2026-12-05T00:00:00Z", "OFF", home: "NYR", away: "WSH", homeScore: 3, awayScore: 2),
            game("2026-12-07T00:00:00Z", "FUT", home: "WSH", away: "NYR"),
        ]
        let line = HockeyContext.noteLine(.init(games: games), fetchedAt: now, now: now, calendar: cal)
        XCTAssertEqual(line, "His team, the Washington Capitals: Capitals lost to the Rangers 2-3 last night; next game vs the Rangers tomorrow at 7:00 PM.")
    }

    func testLiveScoreOnlyWhenFresh() {
        let games = [game("2026-12-05T17:00:00Z", "LIVE", home: "WSH", away: "NYR", homeScore: 1, awayScore: 0)]
        XCTAssertEqual(HockeyContext.noteLine(.init(games: games), fetchedAt: now.addingTimeInterval(-600), now: now, calendar: cal),
                       "His team, the Washington Capitals: Capitals are playing the Rangers right now (1-0 when last checked).")
        XCTAssertNil(HockeyContext.noteLine(.init(games: games), fetchedAt: now.addingTimeInterval(-3 * 3600), now: now, calendar: cal))
    }

    func testOldResultAndEmptyScheduleSayNothing() {
        let old = [game("2026-11-28T00:00:00Z", "OFF", home: "WSH", away: "NYR", homeScore: 1, awayScore: 0)]
        XCTAssertNil(HockeyContext.noteLine(.init(games: old), fetchedAt: now, now: now, calendar: cal))
        XCTAssertNil(HockeyContext.noteLine(.init(games: []), fetchedAt: now, now: now, calendar: cal))
        XCTAssertNil(HockeyContext.noteLine(nil, fetchedAt: nil, now: now, calendar: cal))
    }

    func testRefreshOftenOnlyAroundGameTime() {
        let soon = [game("2026-12-05T18:30:00Z", "FUT", home: "WSH", away: "NYR")]
        XCTAssertEqual(HockeyContext.refreshInterval(.init(games: soon), now: now), 15 * 60)
        let later = [game("2026-12-07T00:00:00Z", "FUT", home: "WSH", away: "NYR")]
        XCTAssertEqual(HockeyContext.refreshInterval(.init(games: later), now: now), 6 * 3600)
    }
}

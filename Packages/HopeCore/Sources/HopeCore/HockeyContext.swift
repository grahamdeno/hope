import Foundation

/// His team's schedule and scores from the NHL's public web API (no key, no account), read leniently:
/// every field is optional, so a change on their side just means fewer details, never a crash.
/// The app fetches it only when "Capitals games" is on; this turns it into one short note line.
public enum HockeyContext {
    /// The Washington Capitals.
    public static let team = "WSH"
    public static let teamName = "Capitals"

    public struct Schedule: Codable, Sendable, Equatable {
        public var games: [Game]?
        public init(games: [Game]?) { self.games = games }
    }

    public struct Name: Codable, Sendable, Equatable {
        public var `default`: String?
        public init(_ value: String?) { self.default = value }
    }

    public struct Team: Codable, Sendable, Equatable {
        public var abbrev: String?
        public var commonName: Name?
        public var placeName: Name?
        public var score: Int?
        public init(abbrev: String?, commonName: String? = nil, placeName: String? = nil, score: Int? = nil) {
            self.abbrev = abbrev
            self.commonName = commonName.map { Name($0) }
            self.placeName = placeName.map { Name($0) }
            self.score = score
        }
    }

    public struct Outcome: Codable, Sendable, Equatable {
        public var lastPeriodType: String?
        public init(lastPeriodType: String?) { self.lastPeriodType = lastPeriodType }
    }

    public struct Game: Codable, Sendable, Equatable {
        public var id: Int?
        public var startTimeUTC: String?
        public var gameState: String?
        public var homeTeam: Team?
        public var awayTeam: Team?
        public var gameOutcome: Outcome?
        public var threeMinRecap: String?
        public var gameCenterLink: String?

        public init(id: Int?, startTimeUTC: String?, gameState: String?, homeTeam: Team?, awayTeam: Team?,
                    gameOutcome: Outcome? = nil, threeMinRecap: String? = nil, gameCenterLink: String? = nil) {
            self.id = id
            self.startTimeUTC = startTimeUTC
            self.gameState = gameState
            self.homeTeam = homeTeam
            self.awayTeam = awayTeam
            self.gameOutcome = gameOutcome
            self.threeMinRecap = threeMinRecap
            self.gameCenterLink = gameCenterLink
        }

        public var start: Date? {
            guard let startTimeUTC else { return nil }
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: startTimeUTC)
        }

        public var isFinal: Bool { gameState == "FINAL" || gameState == "OFF" }
        public var isLive: Bool { gameState == "LIVE" || gameState == "CRIT" }
        var isHome: Bool { homeTeam?.abbrev == HockeyContext.team }
        var us: Team? { isHome ? homeTeam : awayTeam }
        var them: Team? { isHome ? awayTeam : homeTeam }

        /// "the Rangers", or the abbreviation when that's all there is.
        var opponent: String {
            if let name = them?.commonName?.default, !name.isEmpty { return "the " + name }
            return them?.abbrev ?? "their opponent"
        }

        /// Path on nhl.com for the highlights (the 3-minute recap), else the game page.
        public var highlightsPath: String? {
            [threeMinRecap, gameCenterLink].compactMap { $0 }.first { $0.hasPrefix("/") }
        }
    }

    /// The most recent finished game, if it started within `within` before `now`.
    public static func lastFinal(_ games: [Game], now: Date, within: TimeInterval = 40 * 3600) -> Game? {
        games.filter { $0.isFinal && ($0.start.map { $0 <= now && now.timeIntervalSince($0) <= within } ?? false) }
            .max { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
    }

    public static func live(_ games: [Game], now: Date) -> Game? {
        games.first { $0.isLive && ($0.start.map { now.timeIntervalSince($0) < 5 * 3600 } ?? false) }
    }

    /// The next game that hasn't started, within a week.
    public static func next(_ games: [Game], now: Date) -> Game? {
        games.filter { !$0.isFinal && !$0.isLive && ($0.start.map { $0 > now && $0.timeIntervalSince(now) <= 7 * 24 * 3600 } ?? false) }
            .min { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
    }

    /// "Capitals beat the Rangers 4-2 (OT)." / "Capitals lost to the Rangers 2-3."
    public static func resultText(_ game: Game) -> String? {
        guard let ours = game.us?.score, let theirs = game.them?.score else { return nil }
        let extra = game.gameOutcome?.lastPeriodType.flatMap { $0 == "OT" || $0 == "SO" ? " (\($0))" : nil } ?? ""
        let verb = ours > theirs ? "beat" : "lost to"
        return "\(teamName) \(verb) \(game.opponent) \(ours)-\(theirs)\(extra)"
    }

    /// One line for the turn note. `fetchedAt` keeps a live score from being repeated once it's old.
    public static func noteLine(_ schedule: Schedule?, fetchedAt: Date?, now: Date, calendar: Calendar = .current) -> String? {
        guard let games = schedule?.games, !games.isEmpty else { return nil }
        var parts: [String] = []
        if let game = live(games, now: now), let fetchedAt, now.timeIntervalSince(fetchedAt) < 30 * 60 {
            var text = "\(teamName) are playing \(game.opponent) right now"
            if let ours = game.us?.score, let theirs = game.them?.score { text += " (\(ours)-\(theirs) when last checked)" }
            parts.append(text)
        } else if let game = lastFinal(games, now: now), let result = resultText(game) {
            parts.append(result + " " + when(game.start, now: now, calendar: calendar, past: true))
        }
        if let game = next(games, now: now), let start = game.start {
            parts.append("next game \(game.isHome ? "vs" : "at") \(game.opponent) \(when(start, now: now, calendar: calendar, past: false))")
        }
        guard !parts.isEmpty else { return nil }
        return "His team, the Washington Capitals: " + parts.joined(separator: "; ") + "."
    }

    static func when(_ date: Date?, now: Date, calendar: Calendar, past: Bool) -> String {
        guard let date else { return "" }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US")
        if calendar.isDate(date, inSameDayAs: now) {
            f.dateFormat = "h:mm a"
            return past ? "today" : "today at \(f.string(from: date))"
        }
        if past, let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return calendar.component(.hour, from: date) >= 17 ? "last night" : "yesterday"
        }
        if !past, let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            f.dateFormat = "h:mm a"
            return "tomorrow at \(f.string(from: date))"
        }
        f.dateFormat = past ? "EEEE" : "EEEE 'at' h:mm a"
        return past ? "on \(f.string(from: date))" : f.string(from: date)
    }

    /// How long until the next fetch: often around game time, a few times a day otherwise.
    public static func refreshInterval(_ schedule: Schedule?, now: Date) -> TimeInterval {
        let games = schedule?.games ?? []
        let nearGame = games.contains { game in
            guard let start = game.start, !game.isFinal else { return false }
            let offset = now.timeIntervalSince(start)
            return offset > -3600 && offset < 5 * 3600
        }
        return nearGame ? 15 * 60 : 6 * 3600
    }
}

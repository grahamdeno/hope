import Foundation

/// Real-world context for the hidden turn note: his calendar, his phone's battery and the weather where
/// he is. The app gathers the raw values on the phone (each behind its own switch); this only turns them
/// into a few short lines, so the 8B model spends as few tokens as possible on them.
public enum WorldContext {
    public struct Event: Sendable, Equatable {
        public var title: String
        public var start: Date
        public var end: Date
        public var allDay: Bool
        public init(title: String, start: Date, end: Date, allDay: Bool) {
            self.title = title
            self.start = start
            self.end = end
            self.allDay = allDay
        }
    }

    public enum Charging: Sendable, Equatable { case unplugged, charging, full, unknown }

    public struct Weather: Sendable, Equatable, Codable {
        /// Apple's short description, such as "Light Rain" or "Mostly Clear".
        public var condition: String
        public var temperatureC: Double
        public var highC: Double?
        public var lowC: Double?
        /// 0...1, today's chance of rain or snow.
        public var precipitationChance: Double?
        public var fetchedAt: Date
        /// Feels-like temperature now.
        public var feelsLikeC: Double?
        /// UV index now.
        public var uvIndex: Int?
        /// The first hour in the next six with a 50% or higher chance of rain or snow, when it isn't already.
        public var rainFrom: Date?
        public init(condition: String, temperatureC: Double, highC: Double?, lowC: Double?, precipitationChance: Double?, fetchedAt: Date,
                    feelsLikeC: Double? = nil, uvIndex: Int? = nil, rainFrom: Date? = nil) {
            self.condition = condition
            self.temperatureC = temperatureC
            self.highC = highC
            self.lowC = lowC
            self.precipitationChance = precipitationChance
            self.fetchedAt = fetchedAt
            self.feelsLikeC = feelsLikeC
            self.uvIndex = uvIndex
            self.rainFrom = rainFrom
        }
    }

    /// At most this many calendar items reach the note.
    public static let maxEvents = 3
    /// How far ahead the calendar is read.
    public static let lookAhead: TimeInterval = 36 * 3600
    /// Weather older than this is not mentioned.
    public static let weatherMaxAge: TimeInterval = 3 * 3600
    /// Battery at or below this (unplugged) is worth a mention.
    public static let lowBattery = 0.2
    /// Asks her to use the context sparingly. Added once, only when there is context to use.
    public static let hint = "Use the details below only when they fit naturally; most replies shouldn't mention them."

    /// "His calendar: Dentist today 3:00 PM; Team dinner tomorrow 7:00 PM." Nil when nothing is ahead.
    /// Titles that the children guard blocks, or any family mention while the chat is intimate, are dropped.
    public static func calendarLine(_ events: [Event], now: Date, intimate: Bool, calendar: Calendar = .current) -> String? {
        let items = events
            .filter { $0.end > now && $0.start < now.addingTimeInterval(lookAhead) }
            .filter { !ChildrenGuard.blocksText($0.title) && !(intimate && ChildrenGuard.mentionsFamilyInText($0.title)) }
            .sorted { $0.start < $1.start }
            .prefix(maxEvents)
            .compactMap { event -> String? in
                let title = clean(event.title)
                guard !title.isEmpty else { return nil }
                return title + " " + when(event, now: now, calendar: calendar)
            }
        guard !items.isEmpty else { return nil }
        return "His calendar: " + items.joined(separator: "; ") + "."
    }

    /// "now", "today 3:00 PM", "tomorrow 7:00 PM", "today (all day)".
    static func when(_ event: Event, now: Date, calendar: Calendar) -> String {
        if !event.allDay, event.start <= now { return "(happening now)" }
        let day: String
        if calendar.isDate(event.start, inSameDayAs: now) || (event.allDay && event.start < now) {
            day = "today"
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(event.start, inSameDayAs: tomorrow) {
            day = "tomorrow"
        } else {
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.locale = Locale(identifier: "en_US")
            f.dateFormat = "EEEE"
            day = f.string(from: event.start)
        }
        if event.allDay { return day + " (all day)" }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "h:mm a"
        return day + " " + f.string(from: event.start)
    }

    /// Only when it's worth knowing: low and unplugged, or charging. Nil otherwise.
    public static func batteryLine(level: Double?, state: Charging) -> String? {
        switch state {
        case .charging:
            if let level { return "His phone is charging (\(percent(level)))." }
            return "His phone is charging."
        case .unplugged:
            guard let level, level <= lowBattery else { return nil }
            return "His phone battery is low (\(percent(level)))."
        case .full, .unknown:
            return nil
        }
    }

    /// "Weather where he is: Light Rain, 48°F (high 52°F, low 41°F, 70% chance of rain)." Nil when stale.
    public static func weatherLine(_ weather: Weather?, now: Date, fahrenheit: Bool, calendar: Calendar = .current) -> String? {
        guard let weather, now.timeIntervalSince(weather.fetchedAt) <= weatherMaxAge else { return nil }
        let condition = clean(weather.condition)
        var line = "Weather where he is: " + (condition.isEmpty ? "" : condition + ", ") + degrees(weather.temperatureC, fahrenheit)
        if let feels = weather.feelsLikeC, abs(feels - weather.temperatureC) >= 3 { line += ", feels like " + degrees(feels, fahrenheit) }
        if let uv = weather.uvIndex, uv >= 6 { line += ", UV \(uv) (\(uv >= 8 ? "very high" : "high"))" }
        if let rain = weather.rainFrom, rain > now {
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.locale = Locale(identifier: "en_US")
            f.dateFormat = "h a"
            line += ", rain likely from \(f.string(from: rain))"
        }
        var extra: [String] = []
        if let high = weather.highC { extra.append("high " + degrees(high, fahrenheit)) }
        if let low = weather.lowC { extra.append("low " + degrees(low, fahrenheit)) }
        if let chance = weather.precipitationChance, chance >= 0.3 { extra.append("\(percent(chance)) chance of rain or snow") }
        if !extra.isEmpty { line += " (" + extra.joined(separator: ", ") + ")" }
        return line + "."
    }

    /// The lines that go into the turn note, with the hint first. Empty when there is nothing.
    public static func noteLines(calendar: String?, battery: String?, weather: String?) -> [String] {
        noteLines([weather, calendar, battery])
    }

    /// Rounds a coordinate to one decimal place (about 11 km), so only a rough area ever leaves the phone.
    public static func coarse(_ degrees: Double) -> Double {
        (degrees * 10).rounded() / 10
    }

    static func degrees(_ celsius: Double, _ fahrenheit: Bool) -> String {
        fahrenheit ? "\(Int((celsius * 9 / 5 + 32).rounded()))°F" : "\(Int(celsius.rounded()))°C"
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }

    /// One line, at most 40 characters, so a long event title can't eat the budget.
    static func clean(_ text: String) -> String {
        let one = text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return one.count > 40 ? String(one.prefix(39)).trimmingCharacters(in: .whitespaces) + "…" : one
    }
}

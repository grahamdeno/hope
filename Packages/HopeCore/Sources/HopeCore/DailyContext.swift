import Foundation

/// The day around him: sunrise and sunset and the moon (worked out on the phone), public holidays,
/// one moment from history on this day, the air quality, and the book he's reading. Each behind its own
/// switch in What she notices; this only turns the values into short note lines.
public enum DailyContext {
    // MARK: Sun (NOAA's simple solar position formulas; good to a minute or two)

    /// Sunrise and sunset on the day containing `date`, at a latitude and longitude. Nil during polar day or night.
    public static func sunTimes(on date: Date, latitude: Double, longitude: Double, calendar: Calendar = .current) -> (rise: Date, set: Date)? {
        let startOfDay = calendar.startOfDay(for: date)
        guard let dayOfYear = calendar.ordinality(of: .day, in: .year, for: startOfDay) else { return nil }
        let rad = Double.pi / 180
        // Fractional year at local noon.
        let gamma = 2 * Double.pi / 365 * (Double(dayOfYear) - 1)
        let eqTime = 229.18 * (0.000075 + 0.001868 * cos(gamma) - 0.032077 * sin(gamma)
            - 0.014615 * cos(2 * gamma) - 0.040849 * sin(2 * gamma))
        let decl = 0.006918 - 0.399912 * cos(gamma) + 0.070257 * sin(gamma) - 0.006758 * cos(2 * gamma)
            + 0.000907 * sin(2 * gamma) - 0.002697 * cos(3 * gamma) + 0.00148 * sin(3 * gamma)
        let zenith = 90.833 * rad
        let cosHA = cos(zenith) / (cos(latitude * rad) * cos(decl)) - tan(latitude * rad) * tan(decl)
        guard cosHA >= -1, cosHA <= 1 else { return nil }
        let ha = acos(cosHA) / rad
        // Minutes after midnight UTC.
        let riseUTC = 720 - 4 * (longitude + ha) - eqTime
        let setUTC = 720 - 4 * (longitude - ha) - eqTime
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: startOfDay)
        guard let midnightUTC = utc.date(from: parts) else { return nil }
        return (midnightUTC.addingTimeInterval(riseUTC * 60), midnightUTC.addingTimeInterval(setUTC * 60))
    }

    /// "The sun sets at 4:46 PM." before sunset, "The sun rose at 7:12 AM." in the early morning; nil otherwise.
    public static func sunLine(rise: Date?, set: Date?, now: Date, calendar: Calendar = .current) -> String? {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "h:mm a"
        if let rise, now < rise, rise.timeIntervalSince(now) < 4 * 3600 { return "The sun rises at \(f.string(from: rise))." }
        if let set, now < set, set.timeIntervalSince(now) < 4 * 3600 { return "The sun sets at \(f.string(from: set))." }
        if let set, now >= set, now.timeIntervalSince(set) < 2 * 3600 { return "The sun set at \(f.string(from: set)); it's dark out." }
        return nil
    }

    // MARK: Moon

    /// 0 = new moon, 0.5 = full moon.
    public static func moonPhase(_ date: Date) -> Double {
        let knownNew = Date(timeIntervalSince1970: 947_182_440) // 2000-01-06 18:14 UTC
        let synodic = 29.530588853 * 86_400
        let age = date.timeIntervalSince(knownNew).truncatingRemainder(dividingBy: synodic)
        return (age < 0 ? age + synodic : age) / synodic
    }

    /// Only the nights worth a word: full moon or new moon (within about a day).
    public static func moonLine(_ date: Date) -> String? {
        let phase = moonPhase(date)
        if abs(phase - 0.5) < 0.035 { return "There's a full moon tonight." }
        if phase < 0.035 || phase > 0.965 { return "It's a new moon tonight (dark sky)." }
        return nil
    }

    // MARK: Public holidays (Nager.Date)

    public struct Holiday: Codable, Sendable, Equatable {
        public var date: String
        public var localName: String?
        public var name: String?
        /// True for nationwide (federal) holidays.
        public var global: Bool?
        public init(date: String, localName: String?, name: String?, global: Bool?) {
            self.date = date
            self.localName = localName
            self.name = name
            self.global = global
        }
    }

    /// "Today is Christmas Day." / "Christmas Day is in 3 days." (nationwide holidays, within 3 days).
    public static func holidayLine(_ holidays: [Holiday], now: Date, calendar: Calendar = .current) -> String? {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let today = calendar.startOfDay(for: now)
        let upcoming = holidays.compactMap { holiday -> (String, Int)? in
            guard holiday.global ?? true, let day = f.date(from: holiday.date) else { return nil }
            let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: day)).day ?? -1
            let name = WorldContext.clean(holiday.name ?? holiday.localName ?? "")
            return (0...3).contains(days) && !name.isEmpty ? (name, days) : nil
        }.min { $0.1 < $1.1 }
        guard let (name, days) = upcoming else { return nil }
        switch days {
        case 0: return "Today is \(name) (a public holiday)."
        case 1: return "Tomorrow is \(name)."
        default: return "\(name) is in \(days) days."
        }
    }

    // MARK: On this day (Wikipedia)

    public struct OnThisDay: Codable, Sendable, Equatable {
        public var selected: [Event]?
        public init(selected: [Event]?) { self.selected = selected }
        public struct Event: Codable, Sendable, Equatable {
            public var text: String?
            public var year: Int?
            public init(text: String?, year: Int?) {
                self.text = text
                self.year = year
            }
        }
    }

    /// Words that keep an event out: violence, disaster and death, which she shouldn't bring up as small talk.
    static let grimWords = [
        "kill", "killed", "killing", "murder", "massacre", "bomb", "bombing", "attack", "shooting", "shot", "war",
        "battle", "invasion", "invade", "genocide", "terror", "terrorist", "execute", "executed", "execution",
        "dies", "died", "death", "dead", "deaths", "crash", "disaster", "earthquake", "tsunami", "hurricane",
        "fire", "burn", "burned", "assassin", "assassinated", "hostage", "riot", "explosion", "sinks", "sank",
        "famine", "plague", "epidemic", "lynch", "slave", "slavery", "torture", "rape", "abuse", "child",
        "children", "boy", "girl", "suicide", "coup", "arrested", "prison",
    ]

    /// One gentle moment from history for today, the same all day, or nil when none is left after the filter.
    public static func pick(_ feed: OnThisDay?, now: Date, calendar: Calendar = .current) -> OnThisDay.Event? {
        let events = (feed?.selected ?? []).filter { event in
            guard let text = event.text, event.year != nil, text.count <= 220 else { return false }
            let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
            return words.isDisjoint(with: grimWords) && !ChildrenGuard.blocksText(text) && !ImagePrompt.mentionsMinor(text)
        }
        guard !events.isEmpty else { return nil }
        let day = calendar.ordinality(of: .day, in: .year, for: now) ?? 0
        return events[day % events.count]
    }

    public static func onThisDayLine(_ event: OnThisDay.Event?) -> String? {
        guard let event, let text = event.text?.trimmingCharacters(in: .whitespacesAndNewlines), let year = event.year, !text.isEmpty else { return nil }
        return "On this day in \(year): \(text)" + (text.hasSuffix(".") ? "" : ".")
    }

    // MARK: Air quality (Open-Meteo, US AQI)

    /// Only when it matters: unhealthy for sensitive groups (101) and up.
    public static func airQualityLine(usAQI: Int?) -> String? {
        guard let aqi = usAQI, aqi > 100 else { return nil }
        let word = aqi > 200 ? "very unhealthy" : aqi > 150 ? "unhealthy" : "poor"
        return "Air quality where he is is \(word) (AQI \(aqi))."
    }

    // MARK: The book he's reading (Open Library)

    public struct Book: Codable, Sendable, Equatable, Identifiable {
        public var key: String
        public var title: String
        public var author: String?
        public var year: Int?
        public var coverID: Int?
        public var id: String { key }
        public init(key: String, title: String, author: String?, year: Int?, coverID: Int?) {
            self.key = key
            self.title = title
            self.author = author
            self.year = year
            self.coverID = coverID
        }
    }

    /// Open Library's search answer, read leniently.
    public struct BookSearch: Codable, Sendable {
        public var docs: [Doc]?
        public struct Doc: Codable, Sendable {
            public var key: String?
            public var title: String?
            public var author_name: [String]?
            public var first_publish_year: Int?
            public var cover_i: Int?
        }

        public var books: [Book] {
            (docs ?? []).compactMap { doc in
                guard let key = doc.key, let title = doc.title, !title.isEmpty else { return nil }
                return Book(key: key, title: title, author: doc.author_name?.first, year: doc.first_publish_year, coverID: doc.cover_i)
            }
        }
    }

    public static func readingLine(_ book: Book?) -> String? {
        guard let book else { return nil }
        let title = WorldContext.clean(book.title)
        guard !title.isEmpty else { return nil }
        let by = book.author.map { " by " + WorldContext.clean($0) } ?? ""
        return "He's reading \(title)\(by)."
    }
}

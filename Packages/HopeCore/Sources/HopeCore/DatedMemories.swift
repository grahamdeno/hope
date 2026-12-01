import Foundation

/// Dated memories: anniversaries, birthdays, plans and things he mentioned for a day. Found in his
/// messages on the phone (`DateMention`), kept in SwiftData, and brought up by her when they're
/// today, tomorrow or relevant to what he's saying (`DatedMemories`).
public enum DatedKind: String, Codable, Sendable, CaseIterable {
    case anniversary, birthday, plan, mention

    public var label: String {
        switch self {
        case .anniversary: "Anniversary"
        case .birthday: "Birthday"
        case .plan: "Plan"
        case .mention: "Mentioned"
        }
    }

    /// Anniversaries and birthdays come round every year.
    public var yearly: Bool { self == .anniversary || self == .birthday }
}

public struct DatedItem: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var text: String
    /// The day (start of day). For a yearly item only month and day matter.
    public var date: Date
    public var kind: DatedKind
    public var lastRaisedAt: Date?

    public init(id: UUID = UUID(), text: String, date: Date, kind: DatedKind, lastRaisedAt: Date? = nil) {
        self.id = id
        self.text = text
        self.date = date
        self.kind = kind
        self.lastRaisedAt = lastRaisedAt
    }
}

public enum DateMention {
    public struct Found: Equatable, Sendable {
        public let date: Date
        public let kind: DatedKind
        /// The words that named the day.
        public let phrase: String
    }

    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    static func kind(of text: String) -> DatedKind {
        let lower = text.lowercased()
        if lower.range(of: "\\banniversar(y|ies)\\b", options: .regularExpression) != nil { return .anniversary }
        if lower.range(of: "\\b(birthday|bday|b-day)\\b", options: .regularExpression) != nil { return .birthday }
        if lower.range(of: "\\b(going to|gonna|will|we'll|i'll|plan|planning|appointment|meeting|interview|trip|flight|dinner|party|date night|game|concert|visit)\\b", options: .regularExpression) != nil { return .plan }
        return .mention
    }

    /// Days named in `text`, relative to `now`. "May" counts as a month only with a day number.
    public static func find(in text: String, now: Date, calendar: Calendar = .current) -> [Found] {
        let lower = " " + text.lowercased() + " "
        let today = calendar.startOfDay(for: now)
        let kind = kind(of: text)
        var out: [Found] = []
        func add(_ date: Date?, _ phrase: String) {
            guard let date else { return }
            let day = calendar.startOfDay(for: date)
            if !out.contains(where: { $0.date == day }) { out.append(Found(date: day, kind: kind, phrase: phrase)) }
        }
        func matches(_ pattern: String) -> [[String]] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            let ns = lower as NSString
            return regex.matches(in: lower, range: NSRange(location: 0, length: ns.length)).map { m in
                (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            }
        }
        for m in matches("\\b(today|tonight|this evening)\\b") { add(today, m[0]) }
        for m in matches("\\btomorrow\\b") { add(calendar.date(byAdding: .day, value: 1, to: today), m[0]) }
        for m in matches("\\b(on|this|next|coming)?\\s?(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\\b") {
            guard let index = weekdays.firstIndex(of: m[2]) else { continue }
            let todayIndex = calendar.component(.weekday, from: today) - 1
            var ahead = (index - todayIndex + 7) % 7
            if ahead == 0 { ahead = 7 }
            add(calendar.date(byAdding: .day, value: ahead, to: today), m[0].trimmingCharacters(in: .whitespaces))
        }
        let monthAlt = "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"
        func monthIndex(_ s: String) -> Int? { months.firstIndex { $0.hasPrefix(String(s.prefix(3))) } }
        func next(month: Int, day: Int) -> Date? {
            let year = calendar.component(.year, from: today)
            for y in [year, year + 1] {
                guard let d = calendar.date(from: DateComponents(year: y, month: month + 1, day: day)),
                      calendar.component(.day, from: d) == day else { continue }
                // A yearly day is kept as said (its next turn is worked out later); a one-off is the next one.
                if kind.yearly || d >= today { return d }
            }
            return nil
        }
        for m in matches("\\b\(monthAlt)\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b") {
            if let month = monthIndex(m[1]), let day = Int(m[2]), (1...31).contains(day) { add(next(month: month, day: day), m[0]) }
        }
        for m in matches("\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?\(monthAlt)\\b") {
            if let month = monthIndex(m[2]), let day = Int(m[1]), (1...31).contains(day) { add(next(month: month, day: day), m[0]) }
        }
        for m in matches("(?<![\\d/])(\\d{1,2})/(\\d{1,2})(?![\\d/])") {
            if let month = Int(m[1]), let day = Int(m[2]), (1...12).contains(month), (1...31).contains(day) { add(next(month: month - 1, day: day), m[0]) }
        }
        return out
    }
}

public enum DatedMemories {
    /// A raised item isn't raised again for this long.
    public static let quietHours = 20.0
    /// Items in this many days are "coming up".
    public static let horizonDays = 7

    /// The next day it falls on, today included (nil for a one-off in the past).
    public static func occurrence(_ item: DatedItem, from now: Date, calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: item.date)
        guard item.kind.yearly else { return day >= today ? day : nil }
        let md = calendar.dateComponents([.month, .day], from: day)
        let year = calendar.component(.year, from: today)
        for y in [year, year + 1] {
            if let d = calendar.date(from: DateComponents(year: y, month: md.month, day: md.day)), d >= today { return d }
        }
        return nil
    }

    public static func daysUntil(_ item: DatedItem, from now: Date, calendar: Calendar = .current) -> Int? {
        occurrence(item, from: now, calendar: calendar).flatMap {
            calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: $0).day
        }
    }

    /// Today's and tomorrow's items that she hasn't brought up in the last `quietHours`.
    public static func due(_ items: [DatedItem], now: Date, calendar: Calendar = .current) -> [DatedItem] {
        items.filter { item in
            guard let days = daysUntil(item, from: now, calendar: calendar), days <= 1 else { return false }
            if let raised = item.lastRaisedAt, now.timeIntervalSince(raised) < quietHours * 3600 { return false }
            return true
        }.sorted { (daysUntil($0, from: now, calendar: calendar) ?? 99) < (daysUntil($1, from: now, calendar: calendar) ?? 99) }
    }

    /// Items related to what he just said (word overlap), coming up or yearly.
    public static func relevant(_ items: [DatedItem], to message: String, now: Date, limit: Int = 2, calendar: Calendar = .current) -> [DatedItem] {
        items.filter { daysUntil($0, from: now, calendar: calendar) != nil }
            .map { ($0, MemoryRanking.similarity($0.text, message)) }
            .filter { $0.1 >= 0.25 }
            .sorted { $0.1 > $1.1 }
            .prefix(limit).map(\.0)
    }

    /// One line for her note: "Today is your anniversary: …", "Tomorrow: …", "On Fri, Dec 4: …".
    public static func line(_ item: DatedItem, now: Date, calendar: Calendar = .current) -> String {
        let days = daysUntil(item, from: now, calendar: calendar) ?? 0
        let when: String
        switch days {
        case 0: when = "Today"
        case 1: when = "Tomorrow"
        default:
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "EEE, MMM d"
            when = "On " + f.string(from: occurrence(item, from: now, calendar: calendar) ?? item.date)
        }
        let what = item.kind == .anniversary ? " (your anniversary)" : item.kind == .birthday ? " (a birthday)" : ""
        return "\(when)\(what): \(item.text)"
    }

    /// Lines for her note on his turn and for a text she sends first: what's due (bring it up
    /// naturally) and what's relevant to his message.
    public static func noteLines(_ items: [DatedItem], message: String?, now: Date, calendar: Calendar = .current) -> (lines: [String], raised: [UUID]) {
        let due = due(items, now: now, calendar: calendar)
        var chosen = due
        if let message {
            for item in relevant(items, to: message, now: now, calendar: calendar) where !chosen.contains(where: { $0.id == item.id }) {
                chosen.append(item)
            }
        }
        return (chosen.prefix(3).map { line($0, now: now, calendar: calendar) }, due.map(\.id))
    }

    /// The memory text for a mention: his sentence that names the day, clipped.
    public static func text(for message: String, phrase: String) -> String {
        let sentences = message.split(whereSeparator: { ".!?\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
        let sentence = sentences.first { $0.lowercased().contains(phrase.lowercased()) } ?? message
        let clean = "He said: \"" + String(sentence.prefix(160)) + "\""
        return clean
    }
}

import Foundation

/// A reminder or calendar event she offers to add for him. She writes one hidden line at the end of a
/// reply; the app shows it as a card and saves it only after he taps Add. Nothing is saved on its own.
public struct PhoneAction: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case reminder, event }
    public enum Status: String, Codable, Sendable { case proposed, added, declined, failed }

    public var kind: Kind
    public var title: String
    /// When it's due (reminder) or starts (event). Nil only for a reminder without a due date.
    public var date: Date?
    /// True when only a day was given (an all-day event, or a reminder due that day).
    public var allDay: Bool
    /// Event length.
    public var minutes: Int
    public var status: Status = .proposed

    public init(kind: Kind, title: String, date: Date?, allDay: Bool, minutes: Int = 60, status: Status = .proposed) {
        self.kind = kind
        self.title = title
        self.date = date
        self.allDay = allDay
        self.minutes = minutes
        self.status = status
    }

    /// Added to her system prompt only while "Let her add reminders and events" is on.
    public static let instruction = """
    You can add things to his Reminders or Calendar, but only when he asks or clearly agrees. To offer one, \
    end your message with one line in this exact form: [reminder: what | YYYY-MM-DD HH:mm] (leave out the \
    time for a day only, or leave out the date and time for no due date) or [event: what | YYYY-MM-DD HH:mm \
    | minutes] (a date with no time is an all-day event). Use 24-hour time and today's date from your notes. \
    He sees a card and taps Add before anything is saved, so say you've set it up for him to confirm, never \
    that it's done. That line is hidden from him. At most one per message.
    """

    /// `[reminder: …]` or `[event: …]`, closed or running to the end of the line.
    static let marker = "\\[\\s*(reminder|event)\\s*:\\s*([^\\]\\n]*)\\]?"

    /// Removes every action line from what the chat shows.
    public static func strip(_ text: String) -> String {
        var out = text.replacingOccurrences(of: marker, with: "", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(of: "[ \\t]+\\n", with: "\n", options: .regularExpression)
        out = out.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits her reply into the text he sees and the first valid action, if any. Every action line is
    /// removed from the text, valid or not.
    public static func extract(_ reply: String, now: Date, calendar: Calendar = .current) -> (text: String, action: PhoneAction?) {
        var action: PhoneAction?
        if let regex = try? NSRegularExpression(pattern: marker, options: [.caseInsensitive]) {
            let ns = reply as NSString
            for match in regex.matches(in: reply, range: NSRange(location: 0, length: ns.length)) where action == nil {
                let kind = Kind(rawValue: ns.substring(with: match.range(at: 1)).lowercased())
                let body = ns.substring(with: match.range(at: 2))
                if let kind { action = parse(kind: kind, body: body, now: now, calendar: calendar) }
            }
        }
        return (strip(reply), action)
    }

    static func parse(kind: Kind, body: String, now: Date, calendar: Calendar) -> PhoneAction? {
        let parts = body.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let title = cleanTitle(parts.first ?? "")
        guard !title.isEmpty, !ChildrenGuard.blocksText(title), !ImagePrompt.mentionsMinor(title) else { return nil }
        let when = parts.count > 1 ? parseDate(parts[1], calendar: calendar) : nil
        if parts.count > 1, !parts[1].isEmpty, when == nil { return nil }
        switch kind {
        case .reminder:
            return PhoneAction(kind: .reminder, title: title, date: when?.date, allDay: when?.allDay ?? false, minutes: 0)
        case .event:
            guard let when else { return nil }
            // Nothing already over.
            if !when.allDay, when.date < now.addingTimeInterval(-3600) { return nil }
            let minutes = parts.count > 2 ? Int(parts[2].filter(\.isNumber)) ?? 60 : 60
            return PhoneAction(kind: .event, title: title, date: when.date, allDay: when.allDay, minutes: min(max(minutes, 5), 24 * 60))
        }
    }

    static func parseDate(_ raw: String, calendar: Calendar) -> (date: Date, allDay: Bool)? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd h:mm a", "yyyy-MM-dd h:mma"] {
            f.dateFormat = format
            if let date = f.date(from: text) { return (date, false) }
        }
        f.dateFormat = "yyyy-MM-dd"
        if let date = f.date(from: text) { return (calendar.startOfDay(for: date), true) }
        return nil
    }

    static func cleanTitle(_ raw: String) -> String {
        let one = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”*"))
        return one.count > 80 ? String(one.prefix(79)).trimmingCharacters(in: .whitespaces) + "…" : one
    }

    /// "Sat, Dec 6, 3:00 PM", "Sat, Dec 6" or "No due date", for the card.
    public func whenText(calendar: Calendar = .current) -> String {
        guard let date else { return "No due date" }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = allDay ? "EEE, MMM d" : "EEE, MMM d, h:mm a"
        var text = f.string(from: date)
        if kind == .event, !allDay { text += " (\(minutes) min)" }
        if kind == .event, allDay { text += " (all day)" }
        return text
    }

    /// "Today is 2026-12-05." for the turn note, so her dates come out right.
    public static func todayLine(now: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return "Today's date for reminders and events: \(f.string(from: now))."
    }
}

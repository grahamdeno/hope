import Foundation

/// Her overnight look back at the day (his request): while the phone charges at night she reads the
/// day's messages again, in parts, and keeps short notes (things he told her, ideas they explored,
/// his mood, plans, and things to ask about once they've happened). The notes are the same
/// `MemoryItem`s the in-chat upkeep keeps; this file holds the rules, the app runs the model.
public enum DayReview {
    /// The review starts no earlier than this hour (local), so the day is over and it runs before
    /// her morning message is written.
    public static let startHour = 1
    /// It looks back at most this far, so a long gap never means reading weeks of chat in one night.
    public static let lookBack: TimeInterval = 36 * 3600
    /// Nothing to review with fewer messages than this from him since the last review.
    public static let minimumFromHim = 4
    /// One message is clipped to this many characters in the transcript.
    public static let messageLimit = 400
    /// Tokens of transcript per part (the rest of her context holds her sheet, memories and the reply).
    public static let partTokens = 1600
    /// At most this many parts a night (about the last 10k tokens of chat); older parts are skipped.
    public static let maxParts = 6
    /// A follow-up not raised within this long after it became due is let go.
    public static let followUpExpiry: TimeInterval = 4 * 86_400
    /// A follow-up she has raised is removed after this long.
    public static let askedKeep: TimeInterval = 7 * 86_400

    public struct Line: Sendable, Equatable {
        public let fromHim: Bool
        public let text: String
        public let date: Date
        public init(fromHim: Bool, text: String, date: Date) {
            self.fromHim = fromHim
            self.text = text
            self.date = date
        }
    }

    // MARK: When

    /// The next start time: today at `startHour` if that's still ahead, else tomorrow's.
    public static func nextBegin(now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .hour, value: startHour, to: today) ?? now
        return start > now ? start : (calendar.date(byAdding: .day, value: 1, to: start) ?? now.addingTimeInterval(86_400))
    }

    /// Inside the night window (from `startHour` until 7 AM).
    public static func inNightWindow(_ now: Date, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: now)
        return hour >= startHour && hour < 7
    }

    /// Messages to read tonight: after the last reviewed one, and within `lookBack`.
    public static func toReview(_ lines: [Line], reviewedThrough: Date?, now: Date) -> [Line] {
        let floor = max(reviewedThrough ?? .distantPast, now.addingTimeInterval(-lookBack))
        return lines.filter { $0.date > floor && $0.date <= now && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Worth a review: enough from him since the last one.
    public static func worthReviewing(_ lines: [Line]) -> Bool {
        lines.filter(\.fromHim).count >= minimumFromHim
    }

    // MARK: The transcript

    /// The day as plain lines, "[Tue 9:14 PM] Graham: …", cut into parts of about `partTokens`. Only the
    /// newest `maxParts` parts are kept, oldest first. Each part also returns its last message's time
    /// (what "tomorrow" in it is counted from).
    public static func parts(_ lines: [Line], userName: String, calendar: Calendar = .current) -> [(text: String, spokenOn: Date)] {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE h:mm a"
        var out: [(text: String, spokenOn: Date)] = []
        var current: [String] = []
        var used = 0
        var last = Date.distantPast
        for line in lines {
            var text = line.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
            if text.count > messageLimit { text = String(text.prefix(messageLimit)) + "…" }
            let row = "[\(f.string(from: line.date))] \(line.fromHim ? userName : "You"): \(text)"
            let cost = PromptBuilder.estimateTokens(row) + 1
            if used + cost > partTokens, !current.isEmpty {
                out.append((text: current.joined(separator: "\n"), spokenOn: last))
                current = []
                used = 0
            }
            current.append(row)
            used += cost
            last = line.date
        }
        if !current.isEmpty { out.append((text: current.joined(separator: "\n"), spokenOn: last)) }
        return Array(out.suffix(maxParts))
    }

    /// The instruction for one part, after her usual system prompt (sheet and memories).
    public static func instruction(part: String, index: Int, of count: Int, known: [MemoryItem], userName: String) -> String {
        let which = count > 1 ? " (part \(index + 1) of \(count))" : ""
        return """
        It's night and you're looking back over today's messages with \(userName)\(which), below. Note \
        what's worth remembering: things he told you about himself and his day, ideas and subjects you \
        explored together, how he was feeling, plans he mentioned, and things to ask him about once \
        they've happened. Skip small talk and anything already known. \(MemoryRanking.formatRules(userName: userName))

        \(MemoryRanking.knownBlock(known))

        Today's messages:
        \(part)
        """
    }

    // MARK: Follow-ups

    /// When to ask: the day `after` names (counted from when he said it), at noon, or at 6 PM when it's
    /// the same day. No day named: the next morning. Never sooner than two hours after he said it.
    public static func askAfter(_ after: String?, spokenOn: Date, calendar: Calendar = .current) -> Date {
        let spokenDay = calendar.startOfDay(for: spokenOn)
        let day = after.flatMap { DateMention.find(in: $0, now: spokenOn, calendar: calendar).first?.date }
        let target: Date
        if let day, day == spokenDay {
            target = calendar.date(byAdding: .hour, value: 18, to: day) ?? spokenOn
        } else if let day, day > spokenDay {
            target = calendar.date(byAdding: .hour, value: 12, to: day) ?? spokenOn
        } else {
            let next = calendar.date(byAdding: .day, value: 1, to: spokenDay) ?? spokenOn
            target = calendar.date(byAdding: .hour, value: 8, to: next) ?? spokenOn
        }
        return max(target, spokenOn.addingTimeInterval(2 * 3600))
    }

    public struct FollowUp: Sendable, Equatable, Identifiable {
        public var id: UUID
        public var text: String
        public var askAfter: Date
        public var askedAt: Date?
        public init(id: UUID = UUID(), text: String, askAfter: Date, askedAt: Date? = nil) {
            self.id = id
            self.text = text
            self.askAfter = askAfter
            self.askedAt = askedAt
        }
    }

    /// The one follow-up to raise now: due, not asked yet, not stale; the most recently due first.
    public static func dueFollowUp(_ items: [FollowUp], now: Date) -> FollowUp? {
        items.filter { $0.askedAt == nil && $0.askAfter <= now && now.timeIntervalSince($0.askAfter) < followUpExpiry }
            .max { $0.askAfter < $1.askAfter }
    }

    /// Follow-ups to remove: asked a while ago, or never raised in time.
    public static func expired(_ items: [FollowUp], now: Date) -> [UUID] {
        items.filter { item in
            if let asked = item.askedAt { return now.timeIntervalSince(asked) > askedKeep }
            return now.timeIntervalSince(item.askAfter) >= followUpExpiry
        }.map(\.id)
    }

    /// The line in her hidden note.
    public static func followUpLine(_ item: FollowUp) -> String {
        "Ask him how it went, if it fits naturally (once): \(item.text)"
    }
}

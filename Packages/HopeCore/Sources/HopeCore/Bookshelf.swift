import Foundation

/// Minutes he reads each night, kept by calendar day on the phone, for the shelf's "Reading together" card:
/// a nightly goal ring, the streak of nights in a row, and this week's dots.
public struct ReadingLog: Codable, Equatable, Sendable {
    /// Seconds read, by day ("yyyy-MM-dd" in the phone's calendar).
    public var seconds: [String: Double]

    /// A night counts toward the streak once this many minutes were read.
    public static let nightMinutes: Double = 5
    /// Goals he can pick, in minutes.
    public static let goals = [10, 15, 20, 30, 45, 60]
    public static let defaultGoal = 20
    /// One sitting never adds more than this (a reader left open overnight).
    public static let maxSitting: Double = 3 * 3600
    /// Days kept; older ones are dropped.
    public static let keepDays = 120

    public init(seconds: [String: Double] = [:]) {
        self.seconds = seconds
    }

    public static func key(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Adds a sitting (capped, never negative) to the day it ended on, and drops days past `keepDays`.
    public mutating func add(_ elapsed: Double, at date: Date, calendar: Calendar = .current) {
        let value = min(max(elapsed, 0), Self.maxSitting)
        guard value > 0 else { return }
        seconds[Self.key(date, calendar: calendar), default: 0] += value
        if let cutoff = calendar.date(byAdding: .day, value: -Self.keepDays, to: date) {
            let oldest = Self.key(cutoff, calendar: calendar)
            seconds = seconds.filter { $0.key >= oldest }
        }
    }

    public func minutes(on date: Date, calendar: Calendar = .current) -> Double {
        (seconds[Self.key(date, calendar: calendar)] ?? 0) / 60
    }

    /// Nights in a row with at least `nightMinutes`, ending tonight, or last night when tonight has no
    /// reading yet (so the streak isn't shown broken before he's had a chance to read).
    public func streak(today: Date, calendar: Calendar = .current) -> Int {
        var day = today
        if minutes(on: day, calendar: calendar) < Self.nightMinutes {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = yesterday
        }
        var count = 0
        while minutes(on: day, calendar: calendar) >= Self.nightMinutes {
            count += 1
            guard let before = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = before
        }
        return count
    }

    /// Minutes for each day of the week that holds `today`, in the calendar's week order.
    public func week(today: Date, calendar: Calendar = .current) -> [(date: Date, minutes: Double)] {
        guard let interval = calendar.dateInterval(of: .weekOfYear, for: today) else { return [] }
        return (0..<7).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: interval.start) else { return nil }
            return (day, minutes(on: day, calendar: calendar))
        }
    }
}

/// Shelves he names himself (no presets, his rule), each holding books, stories and comics by id.
public struct BookShelf: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var items: [UUID]

    public init(id: UUID = UUID(), name: String, items: [UUID] = []) {
        self.id = id
        self.name = name
        self.items = items
    }

    public static let nameLimit = 40

    /// A shelf name: trimmed, one line, at most `nameLimit` characters; nil when empty.
    public static func cleanName(_ raw: String) -> String? {
        let line = raw.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        return String(line.prefix(nameLimit))
    }

    public func holds(_ id: UUID) -> Bool { items.contains(id) }

    /// Puts it on the shelf (newest first) or takes it off.
    public mutating func toggle(_ id: UUID) {
        if let index = items.firstIndex(of: id) { items.remove(at: index) } else { items.insert(id, at: 0) }
    }
}

/// How far through a book he is, as the shelf shows it.
public enum ShelfProgress {
    /// 0...1 from the paragraph he reached and the paragraph count.
    public static func fraction(read: Int, total: Int) -> Double {
        guard total > 1, read > 2 else { return 0 }
        return min(1, Double(read) / Double(max(total - 3, 1)))
    }

    /// Words still ahead, for "n min left".
    public static func wordsLeft(words: Int, fraction: Double) -> Int {
        max(0, Int((Double(max(words, 0)) * (1 - min(max(fraction, 0), 1))).rounded()))
    }

    /// "38%" style label.
    public static func percent(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }
}

/// What her chat model is asked for on the shelf. Only neutral instructions live here; the passage is the end
/// of what he's read (`LibraryImport.passage`, which leaves out anything the adult-only rule flags).
public enum ShelfPrompts {
    /// Her one line on the "Pick up where you left off" card.
    public static func nudge(title: String, author: String, passage: String) -> String {
        var text = "He is reading \"\(WorldContext.clean(title))\""
        if !author.isEmpty { text += " by \(WorldContext.clean(author))" }
        text += " and stopped partway."
        if !passage.isEmpty { text += " Where he stopped: \"\(passage)\"" }
        text += " Write ONE short sentence, under 25 words, in your own voice, inviting him back to it or offering to read him the next part. No quotes around it, no photo, no emoji."
        return text
    }

    /// "Where we left off": a short recap of what he's read so far.
    public static func recap(title: String, author: String, passage: String) -> String {
        var text = "He is reading \"\(WorldContext.clean(title))\""
        if !author.isEmpty { text += " by \(WorldContext.clean(author))" }
        text += " and wants a reminder of where he left off."
        if !passage.isEmpty { text += " The last part he read: \"\(passage)\"" }
        text += " In two or three short sentences, in your own voice, recap where things stand right now, then say what comes next is waiting. Don't invent events beyond the passage. No photo, no emoji."
        return text
    }

    /// Strips wrapping quotes and extra lines, and caps the length.
    public static func clean(_ raw: String, maxCharacters: Int = 260) -> String? {
        let quotes: Set<Character> = ["\"", "“", "”", "'"]
        // Each line loses its wrapping quotes, then the lines join into one.
        let lines = raw.components(separatedBy: .newlines).map { line -> String in
            var one = line.trimmingCharacters(in: .whitespaces)
            while let first = one.first, quotes.contains(first) { one.removeFirst() }
            while let last = one.last, quotes.contains(last) { one.removeLast() }
            return one.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        var text = lines.joined(separator: " ")
        guard !text.isEmpty else { return nil }
        if text.count > maxCharacters {
            let cut = String(text.prefix(maxCharacters))
            if let end = cut.lastIndex(where: { ".!?".contains($0) }) { text = String(cut[...end]) } else { text = cut + "…" }
        }
        return text
    }
}

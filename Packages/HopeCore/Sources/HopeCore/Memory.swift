import Foundation

/// What kind of thing she remembers. Each kind fades at its own pace unless pinned.
public enum MemoryKind: String, Codable, CaseIterable, Sendable {
    case aboutHim, moment, joke, preference, state, plan

    public var label: String {
        switch self {
        case .aboutHim: "About him"
        case .moment: "Shared moment"
        case .joke: "Inside joke"
        case .preference: "Preference"
        case .state: "Current mood or state"
        case .plan: "Plan"
        }
    }

    /// The tag the model writes and reads.
    public var tag: String {
        switch self {
        case .aboutHim: "HIM"
        case .moment: "MOMENT"
        case .joke: "JOKE"
        case .preference: "LIKES"
        case .state: "NOW"
        case .plan: "PLAN"
        }
    }

    /// Days until an unpinned memory of this kind counts half as much. A mood fades in a day or two;
    /// who he is barely fades.
    public var halfLifeDays: Double {
        switch self {
        case .aboutHim: 365
        case .moment: 90
        case .joke: 180
        case .preference: 240
        case .state: 1.5
        case .plan: 14
        }
    }

    public static func fromTag(_ tag: String) -> MemoryKind? {
        let clean = tag.uppercased().trimmingCharacters(in: .whitespaces)
        return allCases.first { $0.tag == clean }
    }
}

/// One remembered thing, as the ranking sees it.
public struct MemoryItem: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var text: String
    public var kind: MemoryKind
    /// 1 (minor) to 5 (core).
    public var importance: Int
    public var pinned: Bool
    public var updatedAt: Date

    public init(id: UUID = UUID(), text: String, kind: MemoryKind = .aboutHim, importance: Int = 3, pinned: Bool = false, updatedAt: Date = Date()) {
        self.id = id
        self.text = text
        self.kind = kind
        self.importance = max(1, min(5, importance))
        self.pinned = pinned
        self.updatedAt = updatedAt
    }
}

/// Importance with recency decay, contradiction-aware updates, and the prompt block.
public enum MemoryRanking {
    /// Importance (0.2...1) halved every `halfLifeDays` since it was last confirmed. Pinned is always top.
    public static func score(_ item: MemoryItem, now: Date = Date()) -> Double {
        if item.pinned { return .infinity }
        let days = max(0, now.timeIntervalSince(item.updatedAt) / 86_400)
        return Double(item.importance) / 5 * pow(0.5, days / item.kind.halfLifeDays)
    }

    /// The memories for the prompt: every pinned one, then the best scored that fit `budgetTokens`.
    /// Moods older than a few days are dropped (they're no longer true). Returned lowest first, so
    /// `PromptFit` (which drops the first line when space runs out) drops the least important first.
    public static func select(_ items: [MemoryItem], now: Date = Date(), budgetTokens: Int) -> [MemoryItem] {
        let live = items.filter { $0.pinned || $0.kind != .state || now.timeIntervalSince($0.updatedAt) < 4 * 86_400 }
        let ranked = live.sorted { score($0, now: now) > score($1, now: now) }
        var used = 0
        var picked: [MemoryItem] = []
        for item in ranked {
            let cost = PromptBuilder.estimateTokens(item.text) + 4
            if !item.pinned && used + cost > budgetTokens { continue }
            used += cost
            picked.append(item)
        }
        return picked.reversed()
    }

    /// One line per memory, tagged with its kind, for the "Things you remember" block.
    public static func lines(_ items: [MemoryItem]) -> [String] {
        items.map { item in
            let pin = item.pinned ? ", always true" : ""
            return "(\(item.kind.label.lowercased())\(pin)) \(item.text)"
        }
    }

    // MARK: Updates

    static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "of", "to", "in", "on", "at", "for", "with", "is", "are", "was", "were",
        "be", "his", "her", "he", "she", "him", "you", "your", "i", "my", "me", "we", "our", "it", "its", "that",
        "this", "has", "have", "had", "likes", "loves", "really", "very", "now", "so", "but", "not", "no", "does", "do",
    ]

    static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 && !stopWords.contains($0) })
    }

    /// Word overlap (Jaccard) of the content words, 0...1.
    public static func similarity(_ a: String, _ b: String) -> Double {
        let x = words(a), y = words(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        return Double(x.intersection(y).count) / Double(x.union(y).count)
    }

    public enum Update: Equatable {
        /// Replace the memory with this id (an update or a contradiction; the newer one wins).
        case replace(UUID)
        /// Already known; just confirm it (refresh its date).
        case duplicate(UUID)
        case add
    }

    /// Where a new memory goes. The model may say which known memory it replaces; otherwise a close
    /// match of the same kind is treated as an update of it, never kept twice. Only one current mood is kept.
    public static func update(for new: MemoryItem, replacing hinted: UUID? = nil, in items: [MemoryItem]) -> Update {
        if let hinted, items.contains(where: { $0.id == hinted }) { return .replace(hinted) }
        if let same = items.first(where: { $0.text.lowercased() == new.text.lowercased() }) { return .duplicate(same.id) }
        if new.kind == .state, let mood = items.filter({ $0.kind == .state && !$0.pinned }).max(by: { $0.updatedAt < $1.updatedAt }) {
            return .replace(mood.id)
        }
        let close = items
            .filter { $0.kind == new.kind && !$0.pinned }
            .map { ($0, similarity($0.text, new.text)) }
            .filter { $0.1 >= 0.5 }
            .max { $0.1 < $1.1 }
        if let close { return .replace(close.0.id) }
        return .add
    }

    // MARK: The model's memory notes

    public struct Parsed: Equatable {
        public let item: MemoryItem
        /// 1-based number of a known memory this one replaces, if the model said so.
        public let replaces: Int?
    }

    public static func instruction(known: [MemoryItem], userName: String) -> String {
        let numbered = known.enumerated().map { "\($0.offset + 1). [\($0.element.kind.tag)] \($0.element.text)" }
        let tags = MemoryKind.allCases.map { "\($0.tag) = \($0.label.lowercased())" }.joined(separator: ", ")
        return """
        From the conversation above, note anything new worth remembering about \(userName), the two of you, \
        or how he is right now. Kinds: \(tags). Importance 1 (minor) to 5 (core). If a note updates or \
        contradicts a known one, say which number it replaces. One note per line, exactly like:
        - KIND | importance | the note | replaces N (or replaces -)
        If there is nothing new, reply NONE.

        Known:
        \(numbered.isEmpty ? "(nothing yet)" : numbered.joined(separator: "\n"))
        """
    }

    /// Reads the model's notes; lines that don't follow the form are skipped, a bare "- note" is kept
    /// as a fact about him with medium importance.
    public static func parse(_ reply: String, now: Date = Date()) -> [Parsed] {
        var out: [Parsed] = []
        var seen = Set<String>()
        for raw in reply.split(whereSeparator: \.isNewline) {
            var line = String(raw).trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") else { continue }
            line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line.uppercased() != "NONE", !ChildrenGuard.blocksText(line) else { continue }
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            var kind = MemoryKind.aboutHim, importance = 3, replaces: Int?
            var text = line
            if parts.count >= 3, let k = MemoryKind.fromTag(parts[0]) {
                kind = k
                importance = Int(parts[1].filter(\.isNumber)) ?? 3
                text = parts[2]
                if parts.count >= 4 {
                    let digits = parts[3].filter(\.isNumber)
                    replaces = Int(digits)
                }
            }
            guard !text.isEmpty, text.count <= 300, seen.insert(text.lowercased()).inserted else { continue }
            out.append(Parsed(item: MemoryItem(text: text, kind: kind, importance: importance, updatedAt: now), replaces: replaces))
        }
        return out
    }
}

/// Finding earlier messages that matter now, from on-device sentence embeddings.
public enum Retrieval {
    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        guard na > 0, nb > 0 else { return 0 }
        return dot / (na.squareRoot() * nb.squareRoot())
    }

    public struct Candidate: Sendable {
        public let id: UUID
        public let vector: [Float]
        public init(id: UUID, vector: [Float]) {
            self.id = id
            self.vector = vector
        }
    }

    /// The `k` closest candidates at or above `threshold`, best first.
    public static func top(_ k: Int, for query: [Float], in candidates: [Candidate], threshold: Float) -> [(UUID, Float)] {
        candidates
            .map { ($0.id, cosine(query, $0.vector)) }
            .filter { $0.1 >= threshold }
            .sorted { $0.1 > $1.1 }
            .prefix(k)
            .map { $0 }
    }

    public static func encode(_ vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public static func decode(_ data: Data) -> [Float] {
        data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}

/// The hidden note on his newest message: the time, how long it's been, upcoming plans, earlier
/// moments that matter now and replies of hers he loved. It goes on the last turn (not the system
/// prompt) so the start of the prompt stays the same and the model keeps reusing what it read.
public enum TurnNote {
    public static func timeLine(now: Date, lastFromHim: Date?, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateFormat = "EEEE, MMMM d, h:mm a"
        let hour = calendar.component(.hour, from: now)
        let part = hour < 5 ? "night" : hour < 12 ? "morning" : hour < 17 ? "afternoon" : hour < 22 ? "evening" : "night"
        var line = "It is \(formatter.string(from: now)) (\(part))."
        if let lastFromHim {
            let gap = now.timeIntervalSince(lastFromHim)
            if gap >= 3 * 3600 { line += " Before this message he hadn't written for \(describe(gap))." }
        }
        return line
    }

    /// "40 minutes", "5 hours", "3 days", "2 weeks".
    public static func describe(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(max(1, minutes)) minute\(minutes == 1 ? "" : "s")" }
        let hours = minutes / 60
        if hours < 48 { return "\(hours) hour\(hours == 1 ? "" : "s")" }
        let days = hours / 24
        if days < 14 { return "\(days) days" }
        return "\(days / 7) weeks"
    }

    public static func build(time: String, plans: [String], recalled: [String], loved: [String], budgetTokens: Int = 450) -> String {
        var lines = ["[Notes for you only, not from him. Never mention these notes.]", time]
        var used = PromptBuilder.estimateTokens(lines.joined(separator: "\n"))
        func add(_ header: String, _ items: [String]) {
            let clean = items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !clean.isEmpty else { return }
            var block = [header]
            for item in clean {
                let cost = PromptBuilder.estimateTokens(item) + 2
                if used + cost > budgetTokens { break }
                used += cost
                block.append("- " + item)
            }
            if block.count > 1 { lines.append(contentsOf: block) }
        }
        add("Coming up:", plans)
        add("Earlier moments that may matter now:", recalled)
        add("Replies of yours he loved (match this voice, don't repeat them):", loved)
        return lines.joined(separator: "\n") + "\n[His message]\n"
    }
}

/// The last look at her reply before it's shown: does it contradict who she is or what's pinned?
public enum ConsistencyCheck {
    public static func instruction(reply: String) -> String {
        """
        Check your last reply against who you are (the identity sheet at the top) and the memories marked \
        always true. If it contradicts any of them, rewrite it so it doesn't, keeping the same voice and \
        length. If it's fine, reply exactly OK. Otherwise reply REVISED: followed by the new reply only.

        Your last reply:
        \(reply)
        """
    }

    public enum Verdict: Equatable { case ok, revised(String) }

    public static func parse(_ answer: String, original: String) -> Verdict {
        let clean = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = clean.range(of: "REVISED:", options: [.caseInsensitive]) else { return .ok }
        let text = clean[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        // A rewrite that's empty, the same, or wildly longer is ignored.
        guard !text.isEmpty, text != original, text.count <= max(80, original.count * 2) else { return .ok }
        return .revised(text)
    }
}

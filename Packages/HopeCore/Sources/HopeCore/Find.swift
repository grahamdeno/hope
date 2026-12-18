import Foundation

/// One search over everything in Hope (review 2, N8). Plain words first: every word he types must
/// appear (case and accents ignored), a whole-phrase match ranks higher, and newer things break ties.
/// The app adds on-device sentence-embedding matches for messages that share meaning but not words.
/// Nothing here loads a model or leaves the phone.
public enum Find {
    /// Lowercased, accents folded, punctuation turned into spaces.
    public static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        let mapped = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(mapped)
    }

    /// The words of a query, at most eight, each at least one character.
    public static func terms(_ query: String) -> [String] {
        Array(normalize(query).split(separator: " ").map(String.init).filter { !$0.isEmpty }.prefix(8))
    }

    /// 0 when any word is missing; otherwise a score that favours the whole phrase, word starts and
    /// repeated hits. Several fields can be scored and the best kept.
    public static func score(_ text: String, terms: [String]) -> Int {
        guard !terms.isEmpty, !text.isEmpty else { return 0 }
        let haystack = " " + normalize(text) + " "
        var total = 0
        for term in terms {
            guard haystack.contains(term) else { return 0 }
            total += 10
            if haystack.contains(" " + term) { total += 5 }
            total += min(4, haystack.components(separatedBy: term).count - 2)
        }
        if terms.count > 1, haystack.contains(terms.joined(separator: " ")) { total += 20 }
        return total
    }

    /// A short piece of the text around the first matched word, with "…" where it was cut.
    public static func snippet(_ text: String, terms: [String], radius: Int = 60) -> String {
        let clean = text.replacingOccurrences(of: "\n", with: " ")
        guard clean.count > radius * 2 else { return clean }
        let lower = normalize(clean)
        var hit = lower.startIndex
        for term in terms {
            if let range = lower.range(of: term) { hit = range.lowerBound; break }
        }
        let offset = min(clean.count, lower.distance(from: lower.startIndex, to: hit))
        let start = max(0, offset - radius)
        let end = min(clean.count, offset + radius)
        let from = clean.index(clean.startIndex, offsetBy: start)
        let to = clean.index(clean.startIndex, offsetBy: end)
        var piece = String(clean[from..<to]).trimmingCharacters(in: .whitespaces)
        if start > 0 { piece = "…" + piece }
        if end < clean.count { piece += "…" }
        return piece
    }

    /// The score an embedding match gets: below every word match, ordered by closeness.
    public static func meaningScore(cosine: Float) -> Int { max(1, Int(cosine * 9)) }

    /// How close a message's meaning must be to count when its words don't match.
    public static let meaningThreshold: Float = 0.78
}

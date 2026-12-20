import Foundation

/// RedGIFs creators and tags he follows (Found > Following), and the routine pull of their newest
/// clips into Found. Parsing and planning only; the app fetches on the phone through RedGIFs' public
/// API with a guest token (`App/FoundMediaFetch.swift`) and keeps the list in UserDefaults
/// (`App/FollowingStore.swift`). Nothing about him is sent: only the creator's name or the tag.
public enum RedGifsFollow {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case creator, tag
        public var label: String { self == .creator ? "Creator" : "Tag" }
    }

    /// One followed creator or tag.
    public struct Source: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var kind: Kind
        /// The creator's user name or the tag, as RedGIFs writes it (lowercased for creators).
        public var name: String
        public var isOn: Bool
        /// At most this many new clips a day from this one.
        public var maxPerDay: Int
        public var lastCheckedAt: Date?
        /// The last check's problem, shown under the row until a check works again.
        public var lastError: String?

        public init(id: UUID = UUID(), kind: Kind, name: String, isOn: Bool = true, maxPerDay: Int = RedGifsFollow.defaultPerDay,
                    lastCheckedAt: Date? = nil, lastError: String? = nil) {
            self.id = id
            self.kind = kind
            self.name = name
            self.isOn = isOn
            self.maxPerDay = RedGifsFollow.clampPerDay(maxPerDay)
            self.lastCheckedAt = lastCheckedAt
            self.lastError = lastError
        }

        /// "@name" for a creator, "#tag" for a tag: the label kept on each clip saved from it.
        public var label: String { kind == .creator ? "@\(name)" : "#\(name)" }

        /// Same creator or tag (names compare without case).
        public func sameAs(_ other: Source) -> Bool {
            kind == other.kind && name.lowercased() == other.name.lowercased()
        }
    }

    public static let defaultPerDay = 3
    public static let perDayRange = 1...20
    /// Clips asked for in one list request.
    public static let pageSize = 20
    /// The newest clips only: anything older than this is never pulled, even the first time.
    public static let maxAge: TimeInterval = 14 * 86_400
    /// Clip ids remembered so nothing is pulled twice (oldest forgotten first).
    public static let seenLimit = 4_000
    /// A routine check (app open or background) runs at most this often; Check now always runs.
    public static let minInterval: TimeInterval = 3 * 3_600

    public static func clampPerDay(_ n: Int) -> Int { min(max(n, perDayRange.lowerBound), perDayRange.upperBound) }

    // MARK: What he typed or pasted

    /// A creator or tag from what he typed or pasted: a profile link (`redgifs.com/users/<name>`), a tag
    /// or search link (`/gifs/<tag>`, `/browse?tags=<tag>`, `/niches/<name>`), "@name", "#tag", or a bare
    /// name, taken as `plain`. Nil when nothing usable is in it.
    public static func parse(_ input: String, plain: Kind) -> (kind: Kind, name: String)? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        let linkText = text.contains("://") ? text
            : (lower.hasPrefix("redgifs.com/") || lower.hasPrefix("www.redgifs.com/") ? "https://" + text : nil)
        if let linkText, let url = URL(string: linkText),
           let host = url.host?.lowercased(), host == "redgifs.com" || host.hasSuffix(".redgifs.com") {
            let parts = url.path.split(separator: "/").map(String.init)
            if parts.count >= 2, ["users", "u"].contains(parts[0].lowercased()), let name = cleanName(parts[1]) {
                return (.creator, name.lowercased())
            }
            if parts.count >= 2, ["gifs", "niches", "tags"].contains(parts[0].lowercased()), let tag = cleanTag(parts[1]) {
                return (.tag, tag)
            }
            if let tags = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "tags" })?.value,
               let first = tags.split(separator: ",").first, let tag = cleanTag(String(first)) {
                return (.tag, tag)
            }
            return nil
        }
        if text.hasPrefix("@"), let name = cleanName(String(text.dropFirst())) { return (.creator, name.lowercased()) }
        if text.hasPrefix("#"), let tag = cleanTag(String(text.dropFirst())) { return (.tag, tag) }
        switch plain {
        case .creator: return cleanName(text).map { (.creator, $0.lowercased()) }
        case .tag: return cleanTag(text).map { (.tag, $0) }
        }
    }

    /// A RedGIFs user name: letters, digits, `_`, `-` and `.`, 2 to 60 characters.
    static func cleanName(_ raw: String) -> String? {
        let name = (raw.removingPercentEncoding ?? raw).trimmingCharacters(in: .whitespaces)
        guard (2...60).contains(name.count),
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) }) else { return nil }
        return name
    }

    /// A tag: words with spaces between them (a link's `-` or `+` becomes a space), 2 to 60 characters,
    /// each word capitalized as RedGIFs shows tags.
    static func cleanTag(_ raw: String) -> String? {
        let decoded = (raw.removingPercentEncoding ?? raw).replacingOccurrences(of: "+", with: " ").replacingOccurrences(of: "-", with: " ")
        let words = decoded.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        let tag = words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        guard (2...60).contains(tag.count), tag.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "&" || $0 == "'" }) else { return nil }
        return tag
    }

    // MARK: Requests

    /// The newest clips of one creator or tag.
    public static func listURL(_ source: Source) -> URL? {
        switch source.kind {
        case .creator:
            return FoundMedia.https(host: "api.redgifs.com", path: "/v2/users/\(source.name.lowercased())/search",
                                    query: [.init(name: "order", value: "recent"), .init(name: "count", value: String(pageSize)), .init(name: "page", value: "1")])
        case .tag:
            // GIF search sorts newest clips with `latest`.
            return FoundMedia.https(host: "api.redgifs.com", path: "/v2/gifs/search",
                                    query: [.init(name: "search_text", value: source.name), .init(name: "order", value: "latest"),
                                            .init(name: "count", value: String(pageSize)), .init(name: "page", value: "1")])
        }
    }

    /// The page link kept on a saved clip (so Found's duplicate check knows it, and Copy link works).
    public static func watchURL(id: String) -> URL? { FoundMedia.https(host: "www.redgifs.com", path: "/watch/\(id)") }

    // MARK: Answers

    /// One clip in a list answer.
    public struct Clip: Equatable, Sendable {
        public var id: String
        public var created: Date?
        public var creator: String?
        public init(id: String, created: Date?, creator: String?) {
            self.id = id
            self.created = created
            self.creator = creator
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case notFound, unreadable
        public var errorDescription: String? {
            switch self {
            case .notFound: "RedGIFs has no creator or tag by that name."
            case .unreadable: "RedGIFs answered with something Hope couldn't read."
            }
        }
    }

    /// The clips in a list answer, newest first. Clip ids are lowercase letters only (as in a watch link).
    public static func clips(json data: Data) throws -> [Clip] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.unreadable }
        guard let gifs = root["gifs"] as? [[String: Any]] else {
            if root["error"] != nil { throw Failure.notFound }
            throw Failure.unreadable
        }
        let clips = gifs.compactMap { gif -> Clip? in
            guard let raw = gif["id"] as? String else { return nil }
            let id = raw.lowercased()
            guard (3...80).contains(id.count), id.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
            let stamp = (gif["createDate"] as? Double) ?? (gif["createDate"] as? Int).map(Double.init)
            return Clip(id: id, created: stamp.map { Date(timeIntervalSince1970: $0) }, creator: gif["userName"] as? String)
        }
        return clips.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
    }

    // MARK: Planning

    /// Which clips to pull now from one source: newest first, not seen before, not older than
    /// `maxAge`, and no more than what's left of today's allowance (`maxPerDay - pulledToday`).
    public static func pick(_ clips: [Clip], source: Source, seen: Set<String>, pulledToday: Int, now: Date) -> [Clip] {
        let room = max(0, source.maxPerDay - pulledToday)
        guard room > 0 else { return [] }
        var picked: [Clip] = []
        var ids: Set<String> = []
        for clip in clips where !seen.contains(clip.id) && ids.insert(clip.id).inserted {
            if let created = clip.created, now.timeIntervalSince(created) > maxAge { continue }
            picked.append(clip)
            if picked.count == room { break }
        }
        return picked
    }

    /// The calendar day a count belongs to ("2026-12-07", the phone's own time zone).
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Whether a routine check is due (Check now ignores this).
    public static func isDue(lastRun: Date?, now: Date) -> Bool {
        guard let lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= minInterval || now < lastRun
    }

    /// The remembered ids, trimmed to the newest `seenLimit` (they are kept in the order they were seen).
    public static func trimmedSeen(_ ids: [String]) -> [String] {
        ids.count > seenLimit ? Array(ids.suffix(seenLimit)) : ids
    }
}

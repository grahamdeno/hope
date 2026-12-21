import Foundation

/// What he follows (Found > Following), and the routine pull of the newest clips and photos into Found:
/// RedGIFs creators and tags (clips, photos or both, through RedGIFs' public API with a guest token),
/// subreddits and Reddit users (Reddit's keyless public listing, photos only), and gallery pages (the
/// page's pictures). Parsing and planning only; the app fetches on the phone (`App/FoundMediaFetch.swift`)
/// and keeps the list in UserDefaults (`App/Following.swift`). Nothing about him is sent: only the name,
/// tag or page address. No content screening (his rule), except the one line that stays: anything whose
/// title or tags mark it as involving minors (`ComicLink.refuses`) is skipped.
public enum RedGifsFollow {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case creator, tag, subreddit, redditUser, page
        public var label: String {
            switch self {
            case .creator: "RedGIFs creator"
            case .tag: "RedGIFs tag"
            case .subreddit: "Subreddit"
            case .redditUser: "Reddit user"
            case .page: "Gallery page"
            }
        }

        /// The kinds a typed name can be (a gallery page only comes from a link).
        public static let typed: [Kind] = [.creator, .tag, .subreddit, .redditUser]

        public var isRedGifs: Bool { self == .creator || self == .tag }
        public var isReddit: Bool { self == .subreddit || self == .redditUser }
    }

    /// What a RedGIFs creator or tag brings in. Reddit and gallery pages bring photos only.
    public enum Media: String, Codable, Sendable, CaseIterable {
        case clips, photos, both
        public var label: String {
            switch self {
            case .clips: "Clips"
            case .photos: "Photos"
            case .both: "Both"
            }
        }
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
        /// Clips, photos or both (RedGIFs only). Lists saved before photos came in have none: clips.
        public var mediaChoice: Media?

        public init(id: UUID = UUID(), kind: Kind, name: String, isOn: Bool = true, maxPerDay: Int = RedGifsFollow.defaultPerDay,
                    lastCheckedAt: Date? = nil, lastError: String? = nil, media: Media? = nil) {
            self.id = id
            self.kind = kind
            self.name = name
            self.isOn = isOn
            self.maxPerDay = RedGifsFollow.clampPerDay(maxPerDay)
            self.lastCheckedAt = lastCheckedAt
            self.lastError = lastError
            self.mediaChoice = kind.isRedGifs ? media : nil
        }

        /// What this one brings in: Reddit and gallery pages always photos.
        public var media: Media {
            get { kind.isRedGifs ? (mediaChoice ?? .clips) : .photos }
            set { if kind.isRedGifs { mediaChoice = newValue } }
        }

        /// "@name" for a creator, "#tag" for a tag, "r/name", "u/name", or the page's site and path:
        /// the label kept on each item saved from it.
        public var label: String {
            switch kind {
            case .creator: "@\(name)"
            case .tag: "#\(name)"
            case .subreddit: "r/\(name)"
            case .redditUser: "u/\(name)"
            case .page: RedGifsFollow.pageLabel(name)
            }
        }

        /// Same creator or tag (names compare without case).
        public func sameAs(_ other: Source) -> Bool {
            guard kind == other.kind else { return false }
            if kind == .page { return pageKey(name) == pageKey(other.name) }
            return name.lowercased() == other.name.lowercased()
        }

        private func pageKey(_ raw: String) -> String {
            URL(string: raw).map(FoundLinkKey.key) ?? raw.lowercased()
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

    /// What he typed or pasted: a RedGIFs profile link (`redgifs.com/users/<name>`), tag or search link
    /// (`/gifs/<tag>`, `/browse?tags=<tag>`, `/niches/<name>`), a subreddit or Reddit user link
    /// (`reddit.com/r/<name>`, `reddit.com/user/<name>`; a post link follows its subreddit), any other
    /// https link (a gallery page), "@name", "#tag", "r/name", "u/name", or a bare name, taken as `plain`.
    /// Nil when nothing usable is in it.
    public static func parse(_ input: String, plain: Kind) -> (kind: Kind, name: String)? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        let bareSite = ["redgifs.com/", "www.redgifs.com/", "reddit.com/", "www.reddit.com/", "old.reddit.com/"].contains { lower.hasPrefix($0) }
        let linkText = text.contains("://") ? text : (bareSite ? "https://" + text : nil)
        if let linkText, let url = URL(string: linkText), let host = url.host?.lowercased(), !host.isEmpty {
            if host == "redgifs.com" || host.hasSuffix(".redgifs.com") { return redgifsLink(url) }
            if FoundMedia.redditHosts.contains(host) || host == "reddit.com" || host.hasSuffix(".reddit.com") { return redditLink(url) }
            guard url.scheme?.lowercased() == "https", host.contains("."), !text.contains(where: \.isWhitespace) else { return nil }
            return (.page, url.absoluteString)
        }
        if lower.hasPrefix("r/") || lower.hasPrefix("/r/") {
            return cleanSubreddit(String(text.drop(while: { $0 == "/" }).dropFirst(2))).map { (.subreddit, $0) }
        }
        if lower.hasPrefix("u/") || lower.hasPrefix("/u/") {
            return cleanRedditUser(String(text.drop(while: { $0 == "/" }).dropFirst(2))).map { (.redditUser, $0) }
        }
        if text.hasPrefix("@"), let name = cleanName(String(text.dropFirst())) { return (.creator, name.lowercased()) }
        if text.hasPrefix("#"), let tag = cleanTag(String(text.dropFirst())) { return (.tag, tag) }
        switch plain {
        case .creator: return cleanName(text).map { (.creator, $0.lowercased()) }
        case .tag: return cleanTag(text).map { (.tag, $0) }
        case .subreddit: return cleanSubreddit(text).map { (.subreddit, $0) }
        case .redditUser: return cleanRedditUser(text).map { (.redditUser, $0) }
        case .page: return nil
        }
    }

    static func redditLink(_ url: URL) -> (kind: Kind, name: String)? {
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        switch parts[0].lowercased() {
        case "r": return cleanSubreddit(parts[1]).map { (.subreddit, $0) }
        case "u", "user": return cleanRedditUser(parts[1]).map { (.redditUser, $0) }
        default: return nil
        }
    }

    static func redgifsLink(_ url: URL) -> (kind: Kind, name: String)? {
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

    /// A subreddit name as Reddit allows it: letters, digits and `_`, 2 to 21 characters.
    static func cleanSubreddit(_ raw: String) -> String? {
        let name = String((raw.removingPercentEncoding ?? raw).trimmingCharacters(in: .whitespaces).prefix(while: { $0 != "/" && $0 != "?" }))
        guard (2...21).contains(name.count), name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { return nil }
        return name
    }

    /// A Reddit user name: letters, digits, `_` and `-`, 3 to 20 characters.
    static func cleanRedditUser(_ raw: String) -> String? {
        let name = String((raw.removingPercentEncoding ?? raw).trimmingCharacters(in: .whitespaces).prefix(while: { $0 != "/" && $0 != "?" }))
        guard (3...20).contains(name.count), name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        return name
    }

    /// A gallery page's label: its site and path, short.
    static func pageLabel(_ address: String) -> String {
        guard let url = URL(string: address), var host = url.host?.lowercased() else { return address }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = url.path == "/" ? "" : url.path
        let label = host + path
        return label.count > 48 ? String(label.prefix(47)) + "…" : label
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

    /// The newest clips (or, with `photos`, still photos) of one RedGIFs creator or tag. Nil for the others.
    public static func listURL(_ source: Source, photos: Bool = false) -> URL? {
        let type: [URLQueryItem] = photos ? [URLQueryItem(name: "type", value: "i")] : []
        switch source.kind {
        case .creator:
            let query: [URLQueryItem] = [URLQueryItem(name: "order", value: "recent"), URLQueryItem(name: "count", value: String(pageSize)),
                                         URLQueryItem(name: "page", value: "1")]
            return FoundMedia.https(host: "api.redgifs.com", path: "/v2/users/\(source.name.lowercased())/search", query: query + type)
        case .tag:
            // GIF search sorts newest clips with `latest`.
            let query: [URLQueryItem] = [URLQueryItem(name: "search_text", value: source.name), URLQueryItem(name: "order", value: "latest"),
                                         URLQueryItem(name: "count", value: String(pageSize)), URLQueryItem(name: "page", value: "1")]
            return FoundMedia.https(host: "api.redgifs.com", path: "/v2/gifs/search", query: query + type)
        case .subreddit, .redditUser, .page:
            return nil
        }
    }

    /// Every list request one source needs: one per media type for RedGIFs (clips, photos, or both),
    /// Reddit's newest-posts listing, or the gallery page itself.
    public static func listURLs(_ source: Source) -> [URL] {
        switch source.kind {
        case .creator, .tag:
            switch source.media {
            case .clips: return [listURL(source)].compactMap { $0 }
            case .photos: return [listURL(source, photos: true)].compactMap { $0 }
            case .both: return [listURL(source), listURL(source, photos: true)].compactMap { $0 }
            }
        case .subreddit:
            return [FoundMedia.https(host: "www.reddit.com", path: "/r/\(source.name)/new.json",
                                     query: [.init(name: "limit", value: String(redditPageSize)), .init(name: "raw_json", value: "1")])].compactMap { $0 }
        case .redditUser:
            return [FoundMedia.https(host: "www.reddit.com", path: "/user/\(source.name)/submitted.json",
                                     query: [.init(name: "sort", value: "new"), .init(name: "limit", value: String(redditPageSize)),
                                             .init(name: "raw_json", value: "1")])].compactMap { $0 }
        case .page:
            guard let url = URL(string: source.name), url.scheme?.lowercased() == "https" else { return [] }
            return [url]
        }
    }

    /// Posts asked for in one Reddit listing request.
    public static let redditPageSize = 25

    /// The page link kept on a saved clip (so Found's duplicate check knows it, and Copy link works).
    public static func watchURL(id: String) -> URL? { FoundMedia.https(host: "www.redgifs.com", path: "/watch/\(id)") }

    // MARK: Answers

    /// One clip or photo in a list answer.
    public struct Clip: Equatable, Sendable {
        /// What it's remembered by so it never comes twice: the RedGIFs id, or a short key for Reddit
        /// and gallery pictures.
        public var id: String
        public var created: Date?
        public var creator: String?
        /// For a photo: the picture to download (with its other sizes as alternatives). Empty for a
        /// RedGIFs clip, which is fetched by its id.
        public var files: [FoundMedia.Item]
        /// The link kept on the saved item (for Found's duplicate check and Copy link).
        public var link: URL?
        /// The post's or gallery's title and tags, read only for the one line that stays.
        public var title: String
        public var tags: [String]

        public init(id: String, created: Date?, creator: String?, files: [FoundMedia.Item] = [], link: URL? = nil,
                    title: String = "", tags: [String] = []) {
            self.id = id
            self.created = created
            self.creator = creator
            self.files = files
            self.link = link
            self.title = title
            self.tags = tags
        }

        /// A still photo (downloaded directly) rather than a RedGIFs clip.
        public var isPhoto: Bool { !files.isEmpty }
    }

    public enum Failure: LocalizedError, Equatable {
        case notFound, unreadable, redditNotFound, redditRefused, redditBusy, pageUnreadable
        public var errorDescription: String? {
            switch self {
            case .notFound: "RedGIFs has no creator or tag by that name."
            case .unreadable: "RedGIFs answered with something Hope couldn't read."
            case .redditNotFound: "Reddit has no subreddit or user by that name, or it's private or banned."
            case .redditRefused: "Reddit refused the request. It has been closing its free access, so this may not work again."
            case .redditBusy: "Reddit asked Hope to slow down. It will try again at the next check."
            case .pageUnreadable: "That page couldn't be read as a gallery."
            }
        }
    }

    /// What Reddit's error answer means.
    public static func redditFailure(status: Int) -> Failure? {
        switch status {
        case 404, 410, 451: .redditNotFound
        case 401, 403: .redditRefused
        case 429: .redditBusy
        default: nil
        }
    }

    /// The clips and photos in a RedGIFs list answer, newest first. Ids are lowercase letters only (as in a
    /// watch link). A photo (`type` 2, or a picture file) carries its picture, best size first.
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
            let tags = (gif["tags"] as? [String]) ?? []
            var clip = Clip(id: id, created: stamp.map { Date(timeIntervalSince1970: $0) }, creator: gif["userName"] as? String,
                            link: watchURL(id: id), tags: tags)
            if let urls = gif["urls"] as? [String: Any] {
                let pictures = ["hd", "sd"].compactMap { key -> FoundMedia.Item? in
                    guard let raw = urls[key] as? String, let url = URL(string: raw), url.scheme == "https",
                          let host = url.host?.lowercased(), host == "redgifs.com" || host.hasSuffix(".redgifs.com"),
                          FoundMedia.directKind(url) == .image else { return nil }
                    return FoundMedia.Item(url: url, kind: .image, width: (gif["width"] as? Int) ?? 0,
                                           height: (gif["height"] as? Int) ?? 0, source: .web)
                }
                // RedGIFs marks a photo with type 2 (a clip is 1); without a type, a picture file means a photo.
                let type = gif["type"] as? Int
                let isPhoto = type == 2 || (type == nil && !pictures.isEmpty && pictures.count == ["hd", "sd"].filter { urls[$0] != nil }.count)
                if isPhoto { clip.files = FoundMedia.chain(pictures) }
                if isPhoto, clip.files.isEmpty { return nil }
            }
            return clip
        }
        return clips.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
    }

    /// The still photos in a Reddit listing (a subreddit's or user's newest posts), newest first. A
    /// gallery post gives each of its pictures (at most `FoundMedia.maxItems`); videos, GIFs and text
    /// posts give nothing. The subreddit's name and the post's flair count as its tags.
    public static func redditPhotos(json data: Data) throws -> [Clip] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let listing = root["data"] as? [String: Any], let children = listing["children"] as? [[String: Any]] else {
            throw Failure.unreadable
        }
        var out: [Clip] = []
        for child in children {
            guard let post = child["data"] as? [String: Any], let postID = post["id"] as? String,
                  postID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { continue }
            let created = ((post["created_utc"] as? Double) ?? (post["created_utc"] as? Int).map(Double.init)).map { Date(timeIntervalSince1970: $0) }
            let title = (post["title"] as? String) ?? ""
            let tags = [post["subreddit"] as? String, post["link_flair_text"] as? String].compactMap { $0 }
            guard let media = try? RedditLink.media(post: post) else { continue }
            let pictures = media.filter { $0.kind == .image }.prefix(FoundMedia.maxItems)
            for (n, picture) in pictures.enumerated() {
                let item = FoundMedia.Item(url: picture.url, kind: .image, width: picture.width, height: picture.height, source: .reddit)
                out.append(Clip(id: "rd-\(postID.lowercased())-\(n)", created: created, creator: post["author"] as? String,
                                files: [item], link: picture.url, title: title, tags: tags))
            }
        }
        // Newest post first; a gallery's pictures stay in their order.
        return out.enumerated().sorted { lhs, rhs in
            let l = lhs.element.created ?? .distantPast, r = rhs.element.created ?? .distantPast
            return l != r ? l > r : lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// The pictures on a gallery page, in page order (its comic-style page pictures when it has them,
    /// otherwise its shared image tags). The page's title and tags go on each for the one line that stays.
    public static func pagePhotos(html: String, url: URL) -> [Clip] {
        let gallery = ComicLink.gallery(html: html, url: url)
        var pictures = gallery.images
        if pictures.isEmpty {
            pictures = FoundMedia.items(html: html, base: url).filter { $0.kind == .image }.map(\.url)
        }
        var seen: Set<String> = []
        return pictures.compactMap { picture -> Clip? in
            guard picture.scheme?.lowercased() == "https" else { return nil }
            let key = "pg-" + shortHash(FoundLinkKey.key(picture))
            guard seen.insert(key).inserted else { return nil }
            let item = FoundMedia.Item(url: picture, kind: .image, source: .web)
            return Clip(id: key, created: nil, creator: nil, files: [item], link: picture, title: gallery.title, tags: gallery.tags)
        }
    }

    /// A short stable key (64-bit FNV-1a, hex) so remembered page pictures stay small.
    static func shortHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    // MARK: Planning

    /// True when a post's or gallery's title or tags mark it as involving minors (loli, shota, underage
    /// and the like): it is never pulled. The one line that stays (his rule: nothing else is screened).
    public static func refuses(_ clip: Clip) -> Bool {
        (clip.title.isEmpty && clip.tags.isEmpty) ? false : ComicLink.refuses(title: clip.title, tags: clip.tags)
    }

    /// Which items to pull now from one source: newest first, not seen before, not older than
    /// `maxAge`, not marked as involving minors, only the media this source takes, and no more than
    /// what's left of today's allowance (`maxPerDay - pulledToday`).
    public static func pick(_ clips: [Clip], source: Source, seen: Set<String>, pulledToday: Int, now: Date) -> [Clip] {
        let room = max(0, source.maxPerDay - pulledToday)
        guard room > 0 else { return [] }
        var picked: [Clip] = []
        var ids: Set<String> = []
        for clip in clips where !seen.contains(clip.id) && ids.insert(clip.id).inserted {
            if let created = clip.created, now.timeIntervalSince(created) > maxAge { continue }
            if source.media == .clips && clip.isPhoto || source.media == .photos && !clip.isPhoto { continue }
            if refuses(clip) { continue }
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

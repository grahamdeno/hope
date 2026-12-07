import Foundation

/// A link he sends to Hope (the Share sheet, or pasted in the chat): which site it is, what to fetch,
/// and the media in the answer. Parsing only; the app fetches on the phone (`App/FoundMediaFetch.swift`).
/// Whatever is saved stays in Hope's private storage; she shows it later as her own message (`FoundShuffle`).
public enum FoundMedia {
    public enum Kind: String, Codable, Sendable, CaseIterable { case image, gif, video }

    /// One thing to download.
    public struct Item: Equatable, Sendable {
        public enum Source: String, Sendable { case reddit, x, web }
        public var url: URL
        public var kind: Kind
        /// An MP4 that is really a GIF (X's animated GIFs, Reddit's GIF renditions): made into a GIF
        /// on the phone instead of being kept as a video.
        public var playsAsGIF: Bool
        /// Reddit keeps a video's sound in a separate file. These are tried in order; when none is
        /// there the video is kept without sound.
        public var audioCandidates: [URL]
        public var width: Int
        public var height: Int
        public var source: Source
        /// Other files for the same thing, best first (for example the MP4 behind a GIF, or the
        /// page's still picture last). The app tries these when this one can't be fetched, and
        /// prefers an animated one over keeping a still.
        public var alternatives: [Item]

        public init(url: URL, kind: Kind, playsAsGIF: Bool = false, audioCandidates: [URL] = [], width: Int = 0, height: Int = 0,
                    source: Source, alternatives: [Item] = []) {
            self.url = url
            self.kind = kind
            self.playsAsGIF = playsAsGIF
            self.audioCandidates = audioCandidates
            self.width = width
            self.height = height
            self.source = source
            self.alternatives = alternatives
        }

        /// A GIF or a video (anything that moves), as opposed to a still picture.
        public var isAnimated: Bool { kind != .image }
    }

    /// The first item, with the rest (each with its own alternatives, flattened) as its alternatives.
    static func chain(_ candidates: [Item], limit: Int = 5) -> [Item] {
        var seen: Set<URL> = []
        var flat: [Item] = []
        for c in candidates {
            for one in [c] + c.alternatives where seen.insert(one.url).inserted {
                var plain = one
                plain.alternatives = []
                flat.append(plain)
            }
        }
        guard var first = flat.first else { return [] }
        first.alternatives = Array(flat.dropFirst().prefix(limit - 1))
        return [first]
    }

    public enum Site: Equatable, Sendable {
        case reddit
        case x(statusID: String)
        case web
    }

    public enum Failure: LocalizedError, Equatable {
        case badLink, xUnavailable, xNoMedia, noMedia, notMedia, tooBig, videoUnreadable
        public var errorDescription: String? {
            switch self {
            case .badLink: "That doesn't look like an https link."
            case .xUnavailable: "X wouldn't show that post without signing in (it may be deleted, private or marked sensitive)."
            case .xNoMedia: "That X post has no photo, GIF or video in it."
            case .noMedia: "Couldn't find a photo, GIF or video on that page. Try the link to the post itself, or the direct link to the file."
            case .notMedia: "That link isn't a photo, GIF or video."
            case .tooBig: "That file is too big to keep (over \(FoundMedia.maxVideoBytes >> 20) MB for a video, \(FoundMedia.maxImageBytes >> 20) MB for a picture)."
            case .videoUnreadable: "That video couldn't be read on the phone."
            }
        }
    }

    public static let maxImageBytes = ImageImport.maxBytes
    public static let maxVideoBytes = 150 * 1024 * 1024
    /// At most this many items from one gallery are posted.
    public static let maxItems = 4

    static let redditHosts: Set<String> = ["reddit.com", "www.reddit.com", "old.reddit.com", "new.reddit.com", "m.reddit.com",
                                           "np.reddit.com", "redd.it", "i.redd.it", "v.redd.it", "preview.redd.it", "external-preview.redd.it"]
    static let xHosts: Set<String> = ["x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com",
                                      "fxtwitter.com", "vxtwitter.com", "fixupx.com", "fixvx.com"]

    static func https(host: String, path: String, query: [URLQueryItem]? = nil) -> URL? {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = path
        c.queryItems = query
        return c.url
    }

    /// Which site a link is on.
    public static func site(_ url: URL) -> Site {
        let host = url.host?.lowercased() ?? ""
        if redditHosts.contains(host) { return .reddit }
        if let id = xStatusID(url) { return .x(statusID: id) }
        return .web
    }

    // MARK: Links in text

    /// The first https link in what he pasted or shared (http is upgraded), or nil.
    public static func firstLink(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = ImageImport.link(trimmed), !trimmed.contains(where: \.isWhitespace) { return direct }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        for match in detector.matches(in: trimmed, options: [], range: range) {
            if let url = match.url, let clean = ImageImport.link(url.absoluteString) { return clean }
        }
        return nil
    }

    /// A message that is only a link to a post or a media file (Reddit, X, or a direct GIF, image or
    /// video link): the chat offers to have her grab it instead of sending it as text.
    public static func loneMediaLink(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace), let url = ImageImport.link(trimmed) else { return nil }
        switch site(url) {
        case .reddit: return RedditLink.target(url) != nil ? url : nil
        case .x: return url
        case .web: return directItem(url) != nil || redgifsID(url) != nil ? url : nil
        }
    }

    /// A direct link to a media file, as the item to download. An Imgur `.gifv` link is a small
    /// web page around an MP4; its MP4 is fetched instead (a still of it is all the page's tags give).
    public static func directItem(_ url: URL) -> Item? {
        let host = url.host?.lowercased() ?? ""
        if host == "i.imgur.com" || host == "imgur.com", url.pathExtension.lowercased() == "gifv" {
            let id = url.deletingPathExtension().lastPathComponent
            guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                  let mp4 = https(host: "i.imgur.com", path: "/\(id).mp4") else { return nil }
            return Item(url: mp4, kind: .video, source: .web)
        }
        return directKind(url).map { Item(url: url, kind: $0, source: .web) }
    }

    /// A direct link to a media file, by its extension.
    public static func directKind(_ url: URL) -> Kind? {
        switch url.pathExtension.lowercased() {
        case "gif": .gif
        case "jpg", "jpeg", "png", "webp", "heic": .image
        case "mp4", "m4v", "mov": .video
        default: nil
        }
    }

    // MARK: Reddit

    /// Reddit's media (from `RedditLink.media`) as items to download, at most `maxItems`. A v.redd.it
    /// video gets its separate sound files to try; Reddit's MP4 renditions of a GIF play as a GIF.
    public static func items(reddit media: [RedditLink.Media]) -> [Item] {
        var out: [Item] = []
        for m in media {
            let item: Item
            switch m.kind {
            case .gif: item = Item(url: m.url, kind: .gif, width: m.width, height: m.height, source: .reddit)
            case .image: item = Item(url: m.url, kind: .image, width: m.width, height: m.height, source: .reddit)
            case .video:
                let host = m.url.host?.lowercased() ?? ""
                let gifRendition = host.hasSuffix("redd.it") && host != "v.redd.it" && (m.url.query ?? "").contains("format=mp4")
                item = Item(url: m.url, kind: .video, playsAsGIF: gifRendition || m.label == "Video preview",
                            audioCandidates: gifRendition ? [] : redditAudio(for: m.url), width: m.width, height: m.height, source: .reddit)
            }
            out.append(item)
        }
        // A gallery: its items in order. Anything else: only the best one (a GIF, else the video, else
        // the image), with the others as its alternatives, so a GIF that won't download (or turns out
        // to be a still) falls back to the post's MP4 instead of a still picture.
        let gallery = media.contains { $0.label.hasPrefix("Item") }
        return gallery ? Array(out.prefix(maxItems)) : chain(out)
    }

    /// A Reddit post that only gave a still picture, and the media found on the page it links to
    /// (`RedditLink.externalLink`): the page's GIF or video when it has one, with Reddit's still
    /// kept as the last alternative; otherwise Reddit's own.
    public static func preferAnimated(reddit: [Item], external: [Item]) -> [Item] {
        guard let first = reddit.first, reddit.count == 1, !first.isAnimated, !first.alternatives.contains(where: \.isAnimated),
              let found = external.first, found.isAnimated || found.alternatives.contains(where: \.isAnimated) else { return reddit }
        let animatedFirst = ([found] + found.alternatives).filter(\.isAnimated) + ([found] + found.alternatives).filter { !$0.isAnimated }
        return chain(animatedFirst + [first] + first.alternatives)
    }

    /// Where Reddit keeps a v.redd.it video's sound (newer posts first, then older layouts).
    public static func redditAudio(for video: URL) -> [URL] {
        guard video.host?.lowercased() == "v.redd.it", let id = video.path.split(separator: "/").first.map(String.init),
              !id.isEmpty else { return [] }
        return ["DASH_AUDIO_128.mp4", "DASH_AUDIO_64.mp4", "DASH_audio.mp4", "audio"].compactMap {
            https(host: "v.redd.it", path: "/\(id)/\($0)")
        }
    }

    // MARK: X

    /// The post id in an x.com or twitter.com link (`/<user>/status/<id>`, `/i/status/<id>`, `/i/web/status/<id>`).
    public static func xStatusID(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), xHosts.contains(host) else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let i = parts.firstIndex(where: { $0 == "status" || $0 == "statuses" }), i + 1 < parts.count else { return nil }
        let id = parts[i + 1]
        guard !id.isEmpty, id.count <= 20, id.allSatisfy(\.isASCII), id.allSatisfy(\.isNumber) else { return nil }
        return id
    }

    /// X's public embed data for a post (the same answer its embedded posts use; no account).
    public static func xSyndicationURL(id: String) -> URL? {
        https(host: "cdn.syndication.twimg.com", path: "/tweet-result", query: [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "lang", value: "en"),
            URLQueryItem(name: "token", value: xToken(id: id)),
        ])
    }

    /// The token X's embed code sends with a post id: (id / 1e15 * pi) in base 36, without zeros or
    /// the point, exactly as JavaScript's `Number.prototype.toString(36)` writes it.
    public static func xToken(id: String) -> String {
        guard let number = Double(id) else { return "0" }
        return radix36(number / 1e15 * Double.pi).filter { $0 != "0" && $0 != "." }
    }

    /// JavaScript's shortest round-trip base-36 form of a non-negative double (V8's DoubleToRadixCString).
    static func radix36(_ value: Double) -> String {
        let chars = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        guard value.isFinite, value >= 0 else { return "0" }
        var integer = value.rounded(.down)
        var fraction = value - integer
        var delta = max(0.5 * (value.nextUp - value), Double(0).nextUp)
        var digits: [Int] = []
        if fraction >= delta {
            repeat {
                fraction *= 36
                delta *= 36
                let digit = Int(fraction)
                digits.append(digit)
                fraction -= Double(digit)
                if fraction > 0.5 || (fraction == 0.5 && digit & 1 == 1), fraction + delta > 1 {
                    // Round up, carrying into earlier digits (and the integer part).
                    while true {
                        guard let last = digits.popLast() else {
                            integer += 1
                            break
                        }
                        if last + 1 < 36 {
                            digits.append(last + 1)
                            break
                        }
                    }
                    break
                }
            } while fraction >= delta
        }
        var whole = ""
        if integer < 1 { whole = "0" }
        while integer >= 1 {
            let r = integer.truncatingRemainder(dividingBy: 36)
            whole.insert(chars[Int(r)], at: whole.startIndex)
            integer = (integer - r) / 36
        }
        return digits.isEmpty ? whole : whole + "." + String(digits.map { chars[$0] })
    }

    /// The media in X's embed answer: photos at large size, the best MP4 of a video (at most about
    /// 720p), and an animated GIF as a GIF. A quoted post's media counts when the post has none.
    public static func items(xSyndication data: Data) throws -> [Item] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.xUnavailable }
        if let type = root["__typename"] as? String, type != "Tweet" { throw Failure.xUnavailable }
        var found = xItems(root)
        if found.isEmpty, let quoted = root["quoted_tweet"] as? [String: Any] { found = xItems(quoted) }
        guard !found.isEmpty else { throw Failure.xNoMedia }
        return Array(found.prefix(maxItems))
    }

    static func xItems(_ post: [String: Any]) -> [Item] {
        var out: [Item] = []
        for media in (post["mediaDetails"] as? [[String: Any]]) ?? [] {
            let info = media["original_info"] as? [String: Any]
            let w = (info?["width"] as? Int) ?? 0, h = (info?["height"] as? Int) ?? 0
            switch media["type"] as? String {
            case "photo":
                guard let raw = media["media_url_https"] as? String, var c = URLComponents(string: raw), c.scheme == "https" else { continue }
                c.queryItems = [URLQueryItem(name: "name", value: "large")]
                if let url = c.url { out.append(Item(url: url, kind: .image, width: w, height: h, source: .x)) }
            case "video", "animated_gif":
                guard let url = bestMP4((media["video_info"] as? [String: Any])?["variants"] as? [[String: Any]]) else { continue }
                let gif = (media["type"] as? String) == "animated_gif"
                out.append(Item(url: url, kind: .video, playsAsGIF: gif, width: w, height: h, source: .x))
            default:
                continue
            }
        }
        return out
    }

    /// The highest-bitrate MP4 at or under about 720p's bitrate, else the smallest one.
    static func bestMP4(_ variants: [[String: Any]]?) -> URL? {
        let mp4 = (variants ?? []).compactMap { v -> (URL, Int)? in
            guard (v["content_type"] as? String) == "video/mp4", let raw = v["url"] as? String,
                  let url = URL(string: raw), url.scheme == "https" else { return nil }
            return (url, (v["bitrate"] as? Int) ?? 0)
        }
        let capped = mp4.filter { $0.1 <= 2_500_000 }
        return (capped.max { $0.1 < $1.1 } ?? mp4.min { $0.1 < $1.1 })?.0
    }

    // MARK: Any other page

    /// The page's shared media (Open Graph and Twitter card tags, then its own video tags): a video
    /// file first, then a GIF, then a still picture, as one item whose alternatives are the rest. Many
    /// pages point og:video at a web player; only a real file (by its extension or its declared MP4
    /// type) counts as a video. Attribute values may be quoted or not.
    public static func items(html: String, base: URL) -> [Item] {
        let ns = html as NSString
        let scanned = NSRange(location: 0, length: min(ns.length, 600_000))
        var tags: [String: [String]] = [:]
        for tag in elements("meta", in: html, range: scanned) {
            guard let key = attribute("property", in: tag) ?? attribute("name", in: tag),
                  let value = attribute("content", in: tag) else { continue }
            tags[key.lowercased(), default: []].append(value)
        }
        func resolve(_ raw: String?) -> URL? {
            guard let raw, !raw.isEmpty, let url = URL(string: raw, relativeTo: base)?.absoluteURL else { return nil }
            return ImageImport.link(url.absoluteString)
        }
        func values(_ keys: [String]) -> [URL] { keys.flatMap { tags[$0] ?? [] }.compactMap(resolve) }
        let notFiles: Set<String> = ["webm", "ogv", "ogg", "m3u8", "mpd", "html", "htm", "php", "swf", "js"]
        func declaresMP4(_ types: [String]) -> Bool {
            types.contains { let t = $0.lowercased(); return t.hasPrefix("video/mp4") || t.hasPrefix("video/quicktime") }
        }

        var candidates: [Item] = []
        // Videos: og:video by its extension, or with no extension when the page declares an MP4.
        let ogMP4 = declaresMP4(tags["og:video:type"] ?? [])
        for url in values(["og:video:secure_url", "og:video:url", "og:video"]) {
            let ext = url.pathExtension.lowercased()
            if directKind(url) == .video || (ogMP4 && directKind(url) == nil && !notFiles.contains(ext)) {
                candidates.append(Item(url: url, kind: .video, source: .web))
            }
        }
        let streamMP4 = declaresMP4(tags["twitter:player:stream:content_type"] ?? [])
        for url in values(["twitter:player:stream"]) {
            let ext = url.pathExtension.lowercased()
            if directKind(url) == .video || (streamMP4 && directKind(url) == nil && !notFiles.contains(ext)) {
                candidates.append(Item(url: url, kind: .video, source: .web))
            }
        }
        // The page's own <video> and <source> tags.
        for tag in elements("video", in: html, range: scanned) + elements("source", in: html, range: scanned) {
            guard let url = resolve(attribute("src", in: tag)) else { continue }
            let typed = declaresMP4([attribute("type", in: tag) ?? ""])
            if directKind(url) == .video || (typed && directKind(url) == nil) {
                candidates.append(Item(url: url, kind: .video, source: .web))
            }
        }
        // Pictures: a GIF (by extension, or the page says so) before a still. A WebP or other picture
        // may still be animated; the app keeps it as a GIF when it is.
        let gifDeclared = (tags["og:image:type"] ?? []).contains { $0.lowercased() == "image/gif" }
        let pictures = values(["og:image:secure_url", "og:image:url", "og:image", "twitter:image", "twitter:image:src"])
        let gifs = pictures.filter { directKind($0) == .gif || (gifDeclared && directKind($0) == nil) }
        candidates += gifs.map { Item(url: $0, kind: .gif, source: .web) }
        candidates += pictures.filter { !gifs.contains($0) }.map { Item(url: $0, kind: .image, source: .web) }
        return chain(candidates)
    }

    /// Where a page's `<meta http-equiv="refresh" content="0;url=…">` sends it (https only), or nil.
    public static func metaRefresh(html: String, base: URL) -> URL? {
        let ns = html as NSString
        let scanned = NSRange(location: 0, length: min(ns.length, 200_000))
        for tag in elements("meta", in: html, range: scanned) {
            guard attribute("http-equiv", in: tag)?.lowercased() == "refresh", let content = attribute("content", in: tag),
                  let r = content.range(of: "url=", options: .caseInsensitive) else { continue }
            let raw = content[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
            guard let url = URL(string: raw, relativeTo: base)?.absoluteURL else { continue }
            return ImageImport.link(url.absoluteString)
        }
        return nil
    }

    /// Every `<name …>` start tag in the range.
    static func elements(_ name: String, in html: String, range: NSRange) -> [String] {
        guard let pattern = try? NSRegularExpression(pattern: "<\(name)\\b[^>]*>", options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        return pattern.matches(in: html, range: range).map { ns.substring(with: $0.range) }
    }

    /// One attribute's value in a start tag (double-quoted, single-quoted or bare), entities decoded.
    static func attribute(_ name: String, in tag: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        guard let pattern = try? NSRegularExpression(
            pattern: "[\\s\"'/]\(escaped)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))", options: [.caseInsensitive]),
              let m = pattern.firstMatch(in: tag, range: NSRange(location: 0, length: (tag as NSString).length)) else { return nil }
        for i in 1...3 where m.range(at: i).location != NSNotFound {
            var value = (tag as NSString).substring(with: m.range(at: i))
            // A bare value right before "/>" picks up the slash.
            if i == 3, value.hasSuffix("/"), (tag as NSString).substring(from: NSMaxRange(m.range(at: i))).trimmingCharacters(in: .whitespaces) == ">" {
                value.removeLast()
            }
            return decodeEntities(value)
        }
        return nil
    }

    // MARK: RedGIFs

    static let redgifsHosts: Set<String> = ["redgifs.com", "www.redgifs.com", "v3.redgifs.com", "i.redgifs.com", "m.redgifs.com"]

    /// The clip id in a RedGIFs link (`/watch/<id>`, `/ifr/<id>`, `/i/<id>.jpg`). Its page is drawn
    /// by script, so its tags give nothing; the clip comes from RedGIFs' public API instead.
    public static func redgifsID(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), redgifsHosts.contains(host) else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2, ["watch", "ifr", "i"].contains(parts[0].lowercased()) else { return nil }
        let id = (parts[1].split(separator: ".").first.map(String.init) ?? "").lowercased()
        guard (3...80).contains(id.count), id.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return id
    }

    /// RedGIFs' guest token (no account), sent as a bearer token with the clip request.
    public static var redgifsTokenURL: URL? { https(host: "api.redgifs.com", path: "/v2/auth/temporary") }

    public static func redgifsClipURL(id: String) -> URL? { https(host: "api.redgifs.com", path: "/v2/gifs/\(id)") }

    public static func redgifsToken(json data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = root["token"] as? String, !token.isEmpty, !token.contains(where: \.isWhitespace) else { return nil }
        return token
    }

    /// The clip's MP4 (the full one, then the smaller one) from RedGIFs' answer for one clip.
    public static func items(redgifs data: Data) throws -> [Item] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let gif = root["gif"] as? [String: Any], let urls = gif["urls"] as? [String: Any] else { throw Failure.noMedia }
        let w = (gif["width"] as? Int) ?? 0, h = (gif["height"] as? Int) ?? 0
        let files = ["hd", "sd"].compactMap { key -> Item? in
            guard let raw = urls[key] as? String, let url = URL(string: raw), url.scheme == "https",
                  let host = url.host?.lowercased(), host == "redgifs.com" || host.hasSuffix(".redgifs.com"),
                  directKind(url) == .video else { return nil }
            return Item(url: url, kind: .video, width: w, height: h, source: .web)
        }
        let found = chain(files)
        guard !found.isEmpty else { throw Failure.noMedia }
        return found
    }

    static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#38;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x2F;", with: "/")
    }
}

/// What she says when she posts something he sent her: short, clean, generic lines (or one line the
/// chat model writes from `instruction`, which only says what kind of thing it is, never what's in it).
public enum FoundMediaLines {
    public static let lines: [String] = [
        "Look what I found!",
        "I thought you'd like this!",
        "Okay, I had to show you this.",
        "Found this and thought of you.",
        "You have to see this!",
        "Saw this and saved it for you.",
        "This made me think of you.",
        "Look, look, look!",
        "I couldn't keep this one to myself.",
        "Had to share this with you.",
    ]

    /// For a picture he sent her himself in the chat, which she shows him again.
    public static let fromHimLines: [String] = [
        "Came across this one again.",
        "I keep coming back to this one.",
        "Look what I found in our chat.",
        "I love this one.",
        "Remember this?",
        "Found this one again.",
        "This one's a favorite.",
        "Look what I came across!",
    ]

    /// A line that isn't one of the `recent` ones she just used.
    public static func pick(avoiding recent: [String], random: Int, fromHim: Bool = false) -> String {
        let all = fromHim ? fromHimLines : lines
        let fresh = all.filter { !recent.contains($0) }
        let pool = fresh.isEmpty ? all : fresh
        return pool[((random % pool.count) + pool.count) % pool.count]
    }

    public static func noun(_ kind: FoundMedia.Kind) -> String {
        switch kind {
        case .image: "a picture"
        case .gif: "a GIF"
        case .video: "a video clip"
        }
    }

    /// For the chat model: one short excited line to go with it. Says only what kind of thing it is.
    public static func instruction(kind: FoundMedia.Kind, fromHim: Bool = false) -> String {
        if fromHim {
            return """
            You came across \(noun(kind)) he sent you earlier in the chat and you're showing it to him again \
            because you like it. He can see it, so do not describe it. Write only the short message you send \
            with it, in your own voice: one line, under 12 words, warm, like "Remember this one?". No \
            brackets, no quotes.
            """
        }
        return """
        You found \(noun(kind)) online and you're sending it to him in the chat because you think he'll \
        like it. He can see it, so do not describe it. Write only the short message you send with it, in \
        your own voice: one line, under 12 words, excited and warm, like "Look what I found!". No \
        brackets, no quotes.
        """
    }
}

/// The hand-off between the Share extension and the app: one small record per shared item in the App
/// Group container (`ShareInbox/<id>.json`, plus the shared file beside it when it was a file). The
/// app moves each into its own private storage and deletes the record; nothing else reads them.
public enum ShareInbox {
    public static let appGroup = "group.com.grahamdeno.hope"
    public static let folder = "ShareInbox"

    public struct Item: Codable, Equatable, Sendable {
        public var id: UUID
        /// The link he shared, if it was a link.
        public var link: String?
        /// A file the extension copied beside the record (a photo, GIF or video), if it was a file.
        public var file: String?
        /// Always true from the Share sheet; kept only so records decode the same. The app does not gate on it.
        public var adultConfirmed: Bool
        /// Seconds since 1970.
        public var createdAt: Double
        /// True when he picked "Add to her library": the link is a story for her shelf (`StoryLink`), not media for Found.
        public var story: Bool?
        /// With a story from Safari: the page Safari showed him, saved beside the record as HTML, so page 1 isn't
        /// fetched again.
        public var page: String?

        public init(id: UUID = UUID(), link: String?, file: String?, adultConfirmed: Bool, createdAt: Double,
                    story: Bool? = nil, page: String? = nil) {
            self.id = id
            self.link = link
            self.file = file
            self.adultConfirmed = adultConfirmed
            self.createdAt = createdAt
            self.story = story
            self.page = page
        }

        public var isStory: Bool { story == true && link != nil }
    }

    public static func decode(_ data: Data) -> Item? {
        guard let item = try? JSONDecoder().decode(Item.self, from: data) else { return nil }
        // A file name is only ever a plain name inside the inbox folder.
        for name in [item.file, item.page].compactMap({ $0 }) where name.isEmpty || name.contains("/") || name.hasPrefix(".") {
            return nil
        }
        return item
    }
}

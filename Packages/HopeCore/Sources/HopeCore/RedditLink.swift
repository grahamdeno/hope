import Foundation

/// A Reddit post link he pasted, turned into the post's public JSON and the media in it (build 14).
/// Parsing only; the app fetches, only when he taps Download.
public enum RedditLink {
    public enum Target: Equatable, Sendable {
        /// A post: its public JSON listing.
        case post(json: URL)
        /// A file on Reddit's media hosts (i.redd.it, preview.redd.it): download it directly.
        case file(URL)
        /// A v.redd.it video or a short link: follow its redirect to the post first.
        case resolve(URL)
    }

    static let redditHosts = ["reddit.com", "www.reddit.com", "old.reddit.com", "new.reddit.com", "m.reddit.com", "np.reddit.com"]

    static func https(host: String, path: String, query: [URLQueryItem]? = nil) -> URL? {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = path
        c.queryItems = query
        return c.url
    }

    /// What to fetch for a link, or nil when it isn't a Reddit link.
    public static func target(_ url: URL) -> Target? {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        if host == "i.redd.it" || host == "preview.redd.it" || host == "external-preview.redd.it" {
            return parts.isEmpty ? nil : .file(url)
        }
        if host == "v.redd.it" {
            return parts.isEmpty ? nil : .resolve(https(host: "v.redd.it", path: "/" + parts[0])!)
        }
        if host == "redd.it" {
            // redd.it/<id> is the post itself.
            guard let id = parts.first, id.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
            return https(host: "www.reddit.com", path: "/comments/\(id)/.json", query: [URLQueryItem(name: "raw_json", value: "1")]).map { .post(json: $0) }
        }
        guard redditHosts.contains(host) else { return nil }
        // /r/<sub>/comments/<id>/<slug>, /comments/<id>, /r/<sub>/s/<share id> (a share link: resolve).
        if let i = parts.firstIndex(of: "comments"), i + 1 < parts.count {
            return https(host: "www.reddit.com", path: "/comments/\(parts[i + 1])/.json", query: [URLQueryItem(name: "raw_json", value: "1")]).map { .post(json: $0) }
        }
        if parts.count >= 4, parts[0] == "r", parts[2] == "s" { return .resolve(url) }
        if let i = parts.firstIndex(of: "gallery"), i + 1 < parts.count {
            return https(host: "www.reddit.com", path: "/comments/\(parts[i + 1])/.json", query: [URLQueryItem(name: "raw_json", value: "1")]).map { .post(json: $0) }
        }
        return nil
    }

    public enum Failure: LocalizedError, Equatable {
        case notAPost, removed, privateOrGone, noMedia
        public var errorDescription: String? {
            switch self {
            case .notAPost: "That Reddit link isn't a post. Use the link to the post itself."
            case .removed: "That post was removed or deleted, so its media is gone."
            case .privateOrGone: "That post is private, quarantined or gone (Reddit wouldn't show it)."
            case .noMedia: "That post has no GIF, video or image in it."
            }
        }
    }

    public struct Media: Equatable, Sendable, Identifiable {
        public enum Kind: String, Sendable { case gif, video, image }
        public let url: URL
        public let kind: Kind
        public let width: Int
        public let height: Int
        public let label: String
        public var id: String { url.absoluteString }

        public init(url: URL, kind: Kind, width: Int, height: Int, label: String) {
            self.url = url
            self.kind = kind
            self.width = width
            self.height = height
            self.label = label
        }
    }

    /// The media in a post's JSON (the listing Reddit returns for `<post>/.json`), best first. A
    /// gallery gives one entry per item, for him to pick.
    public static func media(json data: Data) throws -> [Media] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw Failure.notAPost }
        let listing = (root as? [Any])?.first ?? root
        guard let post = (((listing as? [String: Any])?["data"] as? [String: Any])?["children"] as? [[String: Any]])?.first?["data"] as? [String: Any]
        else { throw Failure.notAPost }
        return try media(post: post)
    }

    /// A link straight to a file on Reddit's media hosts. A preview.redd.it link to a GIF with a
    /// `format=` other than MP4 (what copying a GIF's link in Reddit often gives) is a still frame of
    /// it; the GIF itself on i.redd.it goes first, and that still only as the fallback.
    public static func fileMedia(_ url: URL) -> [Media] {
        let ext = url.pathExtension.lowercased()
        let format = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name.lowercased() == "format" }?.value?.lowercased()
        if format == "mp4" || ext == "mp4" { return [Media(url: url, kind: .video, width: 0, height: 0, label: "File")] }
        if ext == "gif" {
            if url.host?.lowercased() == "preview.redd.it", let format, !format.isEmpty,
               let original = https(host: "i.redd.it", path: "/" + url.lastPathComponent) {
                return [Media(url: original, kind: .gif, width: 0, height: 0, label: "File"),
                        Media(url: url, kind: .image, width: 0, height: 0, label: "File")]
            }
            return [Media(url: url, kind: .gif, width: 0, height: 0, label: "File")]
        }
        return [Media(url: url, kind: .image, width: 0, height: 0, label: "File")]
    }

    /// The page a link post points at, off Reddit (a RedGIFs, Imgur or Streamable link, or any page),
    /// or nil for a post whose media is on Reddit or that links straight to a still picture. For a
    /// post that gives only a still (Reddit's preview of the page), the app looks there for the GIF
    /// or video itself.
    public static func externalLink(json data: Data) -> URL? {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let listing = (root as? [Any])?.first ?? root
        guard var post = (((listing as? [String: Any])?["data"] as? [String: Any])?["children"] as? [[String: Any]])?.first?["data"] as? [String: Any]
        else { return nil }
        if let parent = (post["crosspost_parent_list"] as? [[String: Any]])?.first { post = parent }
        guard let raw = (post["url_overridden_by_dest"] as? String) ?? (post["url"] as? String),
              let url = ImageImport.link(raw.replacingOccurrences(of: "&amp;", with: "&")), let host = url.host?.lowercased() else { return nil }
        if host == "reddit.com" || host.hasSuffix(".reddit.com") || host == "redd.it" || host.hasSuffix(".redd.it") { return nil }
        if FoundMedia.directKind(url) == .image { return nil }
        return url
    }

    static func media(post: [String: Any]) throws -> [Media] {
        if post["removed_by_category"] is String { throw Failure.removed }
        // A crosspost carries its media on the original.
        if let parent = (post["crosspost_parent_list"] as? [[String: Any]])?.first, let found = try? media(post: parent), !found.isEmpty {
            return found
        }
        var out: [Media] = []
        func add(_ raw: String?, _ kind: Media.Kind, _ w: Any?, _ h: Any?, _ label: String) {
            guard let raw, let url = URL(string: raw.replacingOccurrences(of: "&amp;", with: "&")), url.scheme == "https",
                  !out.contains(where: { $0.url == url }) else { return }
            out.append(Media(url: url, kind: kind, width: (w as? Int) ?? 0, height: (h as? Int) ?? 0, label: label))
        }
        // Gallery: every item, in order.
        if let metadata = post["media_metadata"] as? [String: Any] {
            let order = ((post["gallery_data"] as? [String: Any])?["items"] as? [[String: Any]])?.compactMap { $0["media_id"] as? String }
                ?? metadata.keys.sorted()
            for (n, id) in order.enumerated() {
                guard let item = metadata[id] as? [String: Any], (item["status"] as? String ?? "valid") == "valid",
                      let s = item["s"] as? [String: Any] else { continue }
                let label = "Item \(n + 1) of \(order.count)"
                if let mp4 = s["mp4"] as? String { add(mp4, .video, s["x"], s["y"], label) }
                else if let gif = s["gif"] as? String { add(gif, .gif, s["x"], s["y"], label) }
                else if let u = s["u"] as? String { add(u, .image, s["x"], s["y"], label) }
            }
            if !out.isEmpty { return out }
        }
        // Reddit-hosted video.
        for key in ["secure_media", "media"] {
            if let video = (post[key] as? [String: Any])?["reddit_video"] as? [String: Any] {
                add(video["fallback_url"] as? String, .video, video["width"], video["height"], "Video")
            }
        }
        let preview = post["preview"] as? [String: Any]
        if let video = preview?["reddit_video_preview"] as? [String: Any] {
            add(video["fallback_url"] as? String, .video, video["width"], video["height"], "Video preview")
        }
        // A direct GIF or image link.
        let direct = (post["url_overridden_by_dest"] as? String) ?? (post["url"] as? String)
        if let direct, let url = URL(string: direct), let host = url.host?.lowercased() {
            let ext = url.pathExtension.lowercased()
            if ext == "gif" { add(direct, .gif, nil, nil, "GIF") }
            else if ext == "mp4" { add(direct, .video, nil, nil, "Video") }
            else if host == "i.redd.it" || ["jpg", "jpeg", "png", "webp"].contains(ext) { add(direct, .image, nil, nil, "Image") }
        }
        // Preview variants: Reddit's own GIF and MP4 renditions of an image post.
        if let image = (preview?["images"] as? [[String: Any]])?.first {
            let variants = image["variants"] as? [String: Any]
            if let mp4 = (variants?["mp4"] as? [String: Any])?["source"] as? [String: Any] { add(mp4["url"] as? String, .video, mp4["width"], mp4["height"], "Video") }
            if let gif = (variants?["gif"] as? [String: Any])?["source"] as? [String: Any] { add(gif["url"] as? String, .gif, gif["width"], gif["height"], "GIF") }
            if out.isEmpty, let source = image["source"] as? [String: Any] { add(source["url"] as? String, .image, source["width"], source["height"], "Image") }
        }
        guard !out.isEmpty else { throw Failure.noMedia }
        // A GIF first (no conversion), then video, then still images.
        let rank: [Media.Kind: Int] = [.gif: 0, .video: 1, .image: 2]
        return out.enumerated().sorted { (rank[$0.element.kind]!, $0.offset) < (rank[$1.element.kind]!, $1.offset) }.map(\.element)
    }

    /// What Reddit's error answer means (403 private or quarantined, 404 gone).
    public static func failure(status: Int) -> Failure? {
        switch status {
        case 403, 451: .privateOrGone
        case 404, 410: .privateOrGone
        default: nil
        }
    }
}

/// Limits for turning a video into a GIF on the phone, so a long or large clip can't run it out
/// of memory: at most `maxSeconds`, `fps` frames a second, `maxSide` pixels on the long side.
public enum VideoGIFLimits {
    public static let maxSeconds = 8.0
    public static let fps = 10.0
    public static let maxSide = 480
    public static let maxFrames = 80

    /// The frame times to grab from a clip `duration` seconds long.
    public static func times(duration: Double) -> [Double] {
        guard duration > 0 else { return [] }
        let length = min(duration, maxSeconds)
        let count = min(maxFrames, max(1, Int((length * fps).rounded(.down))))
        return (0..<count).map { Double($0) / fps }
    }

    /// The output size for a `width` x `height` clip.
    public static func size(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (maxSide, maxSide) }
        let scale = min(1, Double(maxSide) / Double(max(width, height)))
        return (max(2, Int((Double(width) * scale).rounded()) / 2 * 2), max(2, Int((Double(height) * scale).rounded()) / 2 * 2))
    }
}

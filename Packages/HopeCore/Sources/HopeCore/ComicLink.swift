import Foundation

/// A comic from a web gallery (Library > Add from link, or Share > Hope > Add to her library): the gallery's page
/// pictures in order, across the gallery's own pages (page 2, 3 …), saved as a comic for her shelf's comic reader
/// with the title from the page. The app downloads them (`App/ComicLinkFetch.swift`); this works out which pictures
/// are the comic's pages. No content screening (his rule), except the one line that always stays: a gallery whose
/// title or tags mark it as sexual content involving minors (loli, shota, underage and the like) is refused.
public enum ComicLink {
    /// Most gallery pages walked.
    public static let maxGalleryPages = 40
    /// Most pictures kept in one comic.
    public static let maxImages = 400
    /// Largest single picture.
    public static let maxImageBytes = 25 * 1024 * 1024
    /// Fewer pictures than this is not a comic.
    public static let minImages = 3

    public struct Gallery: Equatable, Sendable {
        public var title: String
        public var tags: [String]
        public var images: [URL]
        public var numberedPages: [Int: URL]
        public var next: URL?
    }

    public static func gallery(html: String, url: URL) -> Gallery {
        let links = StoryLink.links(html: html, base: url)
        let body = StoryLink.stripChrome(html)
        return Gallery(title: StoryLink.title(html: html, host: url.host ?? ""),
                       tags: tags(html: html, links: links),
                       images: images(body: body, base: url),
                       numberedPages: StoryLink.numbered(links, page: url),
                       next: StoryLink.next(links, page: url))
    }

    // MARK: The one line that stays

    /// Words in a title or tag that mark a gallery as involving minors.
    static let minorTags: [String] = [
        "loli", "lolis", "lolicon", "shota", "shotas", "shotacon", "toddlercon", "underage", "under age", "under-age",
        "child", "children", "kid", "kids", "preteen", "pre-teen", "minor", "minors", "jailbait", "cub", "cubs",
        "elementary school", "middle school", "grade school", "infant", "toddler",
    ]

    /// True when the title or any tag marks the gallery as involving minors; the whole comic is then refused.
    public static func refuses(title: String, tags: [String]) -> Bool {
        let texts = [title] + tags
        for text in texts {
            let lower = " " + text.lowercased().replacingOccurrences(of: "[^a-z0-9\\- ]", with: " ", options: .regularExpression) + " "
            let spaced = lower.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            for term in minorTags where spaced.contains(" \(term) ") { return true }
            // Joined forms on tag pages ("loli-hentai", "shotacon_comics") and ages under 18 ("16yo").
            if ["loli", "shota", "underage", "jailbait", "toddlercon"].contains(where: spaced.contains) { return true }
            if spaced.range(of: #"\b([0-9]|1[0-7])[\s-]*(yo|y o|years?[\s-]*old)\b"#, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    /// The gallery's tags: link text of tag, category, parody, character and artist links, plus meta keywords.
    static func tags(html: String, links: [StoryLink.Link]) -> [String] {
        var out: [String] = []
        let tagPaths = ["/tag/", "/tags/", "/category/", "/categories/", "/parody/", "/parodies/", "/character/",
                        "/characters/", "/genre/", "/genres/", "/search/", "?tag=", "&tag="]
        for link in links {
            let path = link.url.absoluteString.lowercased()
            guard tagPaths.contains(where: path.contains) else { continue }
            let text = link.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, text.count <= 60 { out.append(text) }
            // The tag's own name from its address too (a tag link can be an icon with no text).
            if let last = link.url.path.split(separator: "/").last {
                out.append(last.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " "))
            }
        }
        if let keywords = LibraryImport.firstMatch(#"<meta[^>]+name=["']keywords["'][^>]+content=["']([^"']+)["']"#, in: html) {
            out += keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        for tag in LibraryImport.allMatches(#"<meta[^>]+property=["'](?:article|video|book):tag["'][^>]+content=["'][^"']+["']"#, in: html) {
            if let value = LibraryImport.firstMatch(#"content=["']([^"']+)["']"#, in: tag) { out.append(value) }
        }
        return out
    }

    // MARK: The pictures

    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "avif"]

    static func isImageFile(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// The comic's pages: links straight to full-size pictures when the gallery has them, else the pictures shown,
    /// keeping the biggest set that sits in one folder (the pages), not logos, icons, ads or other galleries' covers.
    static func images(body: String, base: URL) -> [URL] {
        let linked = linkedImages(body: body, base: base)
        let shown = shownImages(body: body, base: base)
        let fromLinks = bestGroup(linked)
        let fromShown = bestGroup(shown)
        let picked = fromLinks.count >= minImages && fromLinks.count * 5 >= fromShown.count * 4 ? fromLinks : fromShown
        return Array(picked.prefix(maxImages))
    }

    /// <a href="…/page-01.jpg"> links.
    static func linkedImages(body: String, base: URL) -> [URL] {
        LibraryImport.allMatches(#"<a\b[^>]*href\s*=\s*["'][^"']+["']"#, in: body).compactMap { tag in
            guard let href = LibraryImport.firstMatch(#"href\s*=\s*["']([^"']+)["']"#, in: tag) else { return nil }
            return resolve(href, base: base).flatMap { isImageFile($0) ? $0 : nil }
        }
    }

    /// <img> pictures, from the lazy-load attributes first (the real picture), then srcset's largest, then src.
    static func shownImages(body: String, base: URL) -> [URL] {
        LibraryImport.allMatches(#"<img\b[^>]*>"#, in: body).compactMap { tag in
            for name in ["data-src", "data-lazy-src", "data-original", "data-full", "data-url", "data-lazy"] {
                if let raw = LibraryImport.firstMatch(name + #"\s*=\s*["']([^"']+)["']"#, in: tag), let url = resolve(raw, base: base) {
                    return url
                }
            }
            if let set = LibraryImport.firstMatch(#"(?:data-)?srcset\s*=\s*["']([^"']+)["']"#, in: tag), let url = largest(srcset: set, base: base) {
                return url
            }
            if let raw = LibraryImport.firstMatch(#"\bsrc\s*=\s*["']([^"']+)["']"#, in: tag) { return resolve(raw, base: base) }
            return nil
        }
    }

    static func resolve(_ raw: String, base: URL) -> URL? {
        let text = LibraryImport.decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.lowercased().hasPrefix("data:"), !text.lowercased().hasPrefix("javascript:") else { return nil }
        guard var url = URL(string: text, relativeTo: base)?.absoluteURL else { return nil }
        if url.scheme?.lowercased() == "http", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = "https"
            url = parts.url ?? url
        }
        guard url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }

    static func largest(srcset: String, base: URL) -> URL? {
        var best: (URL, Double)?
        for part in srcset.split(separator: ",") {
            let bits = part.split(whereSeparator: \.isWhitespace)
            guard let first = bits.first, let url = resolve(String(first), base: base) else { continue }
            let size = bits.count > 1 ? Double(bits[1].dropLast()) ?? 1 : 1
            if best == nil || size > best!.1 { best = (url, size) }
        }
        return best?.0
    }

    static let junkNames = ["logo", "icon", "avatar", "banner", "sprite", "favicon", "emoji", "button", "placeholder",
                            "loading", "spinner", "blank", "pixel", "ads", "advert"]

    /// The pictures of the largest folder (same host and path without the file name), in page order, each once.
    static func bestGroup(_ urls: [URL]) -> [URL] {
        var groups: [String: [URL]] = [:]
        var order: [String] = []
        var seen: Set<String> = []
        for url in urls {
            let name = url.lastPathComponent.lowercased()
            if junkNames.contains(where: name.contains) { continue }
            let key = url.absoluteString
            guard seen.insert(key).inserted else { continue }
            let folder = (url.host ?? "") + url.deletingLastPathComponent().path
            if groups[folder] == nil { order.append(folder) }
            groups[folder, default: []].append(url)
        }
        var best: [URL] = []
        for folder in order where (groups[folder]?.count ?? 0) > best.count { best = groups[folder] ?? [] }
        return best
    }

    // MARK: Several gallery pages

    /// The pictures of all gallery pages, in order, each once, at most `maxImages`.
    public static func join(_ pages: [[URL]]) -> [URL] {
        var seen: Set<String> = []
        var out: [URL] = []
        for page in pages {
            for url in page where seen.insert(url.absoluteString).inserted {
                out.append(url)
                if out.count >= maxImages { return out }
            }
        }
        return out
    }

    /// Whether page 1 looks like a comic (enough page pictures) rather than a story.
    public static func looksLikeComic(_ gallery: Gallery, storyWords: Int) -> Bool {
        gallery.images.count >= minImages && storyWords < 300
    }
}

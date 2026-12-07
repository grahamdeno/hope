import Foundation

/// A story from a web page (Library > Add from link, or Share > Hope > Add to her library from Safari): only the
/// story's own text is kept (reader-style: menus, ads, comments and related links go), with the title and author
/// from the page. A story split over several pages (page 2, 3 …) is joined into one book. The app fetches the
/// pages (`App/StoryLinkFetch.swift`); this works out what to keep and which page comes next. Like any reader, the
/// text is kept as it is, with no content screening (his rule: no guardrails outside AI generation).
public enum StoryLink {
    /// Most pages joined into one book.
    public static let maxPages = 60
    /// Largest single page read.
    public static let maxBytesPerPage = 4 * 1024 * 1024
    /// Fewer words than this on the first page means the page had no story the app could find.
    public static let minWords = 50

    public struct Page: Equatable, Sendable {
        public var title: String
        public var author: String
        public var paragraphs: [String]
        /// Numbered pages of the same story this page links to (page 2, 3 …), in order.
        public var numberedPages: [Int: URL]
        /// A "next page" link, for sites without numbered page links.
        public var next: URL?
    }

    // MARK: The link

    /// The story's first page: a link to page 3 starts from page 1, so the whole story comes in.
    public static func firstPage(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.fragment = nil
        if let items = parts.queryItems, items.contains(where: { pageKeys.contains($0.name.lowercased()) }) {
            let kept = items.filter { !pageKeys.contains($0.name.lowercased()) }
            parts.queryItems = kept.isEmpty ? nil : kept
        }
        if let range = parts.path.range(of: #"/page/\d+/?$"#, options: .regularExpression) {
            parts.path.removeSubrange(range)
            if parts.path.isEmpty { parts.path = "/" }
        }
        return parts.url ?? url
    }

    /// Whether a shared link is already a later page (then the page Safari handed over is not page 1).
    public static func isLaterPage(_ url: URL) -> Bool {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        let plain = parts?.url?.absoluteString ?? url.absoluteString
        return firstPage(url).absoluteString != plain
    }

    /// Query names that mean a page number. Not "p", which WordPress uses for the post itself.
    static let pageKeys: Set<String> = ["page", "pg"]

    // MARK: Reading a page

    public static func page(html: String, url: URL) -> Page {
        let title = Self.title(html: html, host: url.host ?? "")
        let author = Self.author(html: html)
        let links = Self.links(html: html, base: url)
        let body = stripChrome(html)
        return Page(title: title, author: author, paragraphs: paragraphs(body: body),
                    numberedPages: numbered(links, page: url), next: next(links, page: url))
    }

    /// Class names the common story sites put around the story text.
    static let storyClasses = ["aa_ht", "b-story-body-x", "b-story-body", "storytext", "story-text", "story-body",
                               "storycontent", "story-content", "chapter-content", "chapter-text", "userstuff",
                               "entry-content", "post-content", "article-body", "article-content", "text-content"]

    /// The story's paragraphs: the story container when the page marks it, else <article>, else the longest run of
    /// text paragraphs on the page.
    static func paragraphs(body: String) -> [String] {
        for name in storyClasses {
            let inner = elements(withClass: name, in: body)
            if inner.isEmpty { continue }
            let found = split(inner.joined(separator: "\n\n"))
            if wordCount(found) >= minWords { return found }
        }
        if let article = elements(named: "article", in: body).max(by: { $0.count < $1.count }) {
            let found = split(article)
            if wordCount(found) >= minWords * 2 { return found }
        }
        return longestRun(body)
    }

    static func split(_ html: String) -> [String] {
        LibraryImport.plainText(fromHTML: html)
            .components(separatedBy: "\n\n")
            .map { $0.replacingOccurrences(of: "[ \\t\\u00A0]+", with: " ", options: .regularExpression)
                .replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public static func wordCount(_ paragraphs: [String]) -> Int {
        paragraphs.reduce(0) { $0 + $1.split(whereSeparator: \.isWhitespace).count }
    }

    /// Scripts, styles, menus, headers, footers, sidebars, forms and comments go before anything is read.
    static func stripChrome(_ html: String) -> String {
        var t = html
        for pattern in ["(?is)<head\\b.*?</head>", "(?is)<script\\b.*?</script>", "(?is)<style\\b.*?</style>",
                        "(?is)<noscript\\b.*?</noscript>", "(?is)<!--.*?-->", "(?is)<nav\\b.*?</nav>",
                        "(?is)<footer\\b.*?</footer>", "(?is)<aside\\b.*?</aside>", "(?is)<form\\b.*?</form>",
                        "(?is)<svg\\b.*?</svg>"] {
            t = t.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return t
    }

    /// Inner HTML of every element whose class list has `name`.
    static func elements(withClass name: String, in html: String) -> [String] {
        let pattern = "<([a-zA-Z][a-zA-Z0-9]*)\\b[^>]*\\bclass\\s*=\\s*[\"'][^\"']*(?<![A-Za-z0-9_-])"
            + NSRegularExpression.escapedPattern(for: name) + "(?![A-Za-z0-9_-])[^\"']*[\"'][^>]*>"
        return inner(pattern: pattern, in: html)
    }

    static func elements(named tag: String, in html: String) -> [String] {
        inner(pattern: "<(\(tag))\\b[^>]*>", in: html)
    }

    /// For each opening tag the pattern finds (group 1 = tag name), the HTML up to its matching close tag. Nested
    /// matches inside an earlier one are skipped.
    static func inner(pattern: String, in html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        var out: [String] = []
        var coveredTo = 0
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            guard match.range.location >= coveredTo else { continue }
            let tag = ns.substring(with: match.range(at: 1)).lowercased()
            let start = match.range.location + match.range.length
            guard let end = closing(tag: tag, in: ns, from: start) else { continue }
            out.append(ns.substring(with: NSRange(location: start, length: end - start)))
            coveredTo = end
        }
        return out
    }

    /// Where the close tag that matches an open `tag` (already open before `from`) starts.
    static func closing(tag: String, in ns: NSString, from: Int) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: "<(/?)\(tag)\\b[^>]*?(/?)>", options: [.caseInsensitive]) else { return nil }
        var depth = 1
        for match in regex.matches(in: ns as String, range: NSRange(location: from, length: ns.length - from)) {
            let isClose = match.range(at: 1).length > 0
            let selfClosing = match.range(at: 2).length > 0
            if isClose { depth -= 1 } else if !selfClosing { depth += 1 }
            if depth == 0 { return match.range.location }
        }
        return nil
    }

    /// Without a marked container: the longest run of <p> paragraphs that sit close together and aren't mostly
    /// links (the story), rather than scattered blurbs and comments.
    static func longestRun(_ html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "(?is)<p\\b[^>]*>(.*?)</p>") else { return [] }
        let ns = html as NSString
        var best: [String] = []
        var bestWords = 0
        var run: [String] = []
        var runWords = 0
        var lastEnd = -1
        func close() {
            if runWords > bestWords { best = run; bestWords = runWords }
            run = []
            runWords = 0
        }
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let inner = ns.substring(with: match.range(at: 1))
            let text = split(inner).joined(separator: "\n")
            let words = text.split(whereSeparator: \.isWhitespace).count
            let linkText = allLinkText(inner)
            let gap = lastEnd < 0 ? 0 : match.range.location - lastEnd
            if gap > 800 { close() }
            lastEnd = match.range.location + match.range.length
            guard words > 0 else { continue }
            if linkText.count * 2 > text.count { continue }
            run.append(text)
            runWords += words
        }
        close()
        return best
    }

    static func allLinkText(_ html: String) -> String {
        LibraryImport.allMatches("(?is)<a\\b[^>]*>(.*?)</a>", in: html)
            .map { $0.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression) }
            .joined()
    }

    // MARK: Title and author

    /// og:title, then the first <h1>, then <title>, without the site's name or a page number on the end.
    public static func title(html: String, host: String) -> String {
        let og = LibraryImport.firstMatch(#"<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']"#, in: html)
            ?? LibraryImport.firstMatch(#"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:title["']"#, in: html)
        let h1 = LibraryImport.firstMatch(#"(?s)<h1\b[^>]*>(.*?)</h1>"#, in: html)
            .map { $0.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression) }
        let tag = LibraryImport.firstMatch(#"<title[^>]*>([^<]+)</title>"#, in: html)
        let site = LibraryImport.firstMatch(#"<meta[^>]+property=["']og:site_name["'][^>]+content=["']([^"']+)["']"#, in: html)
        let raw = [og, h1, tag].compactMap { $0 }
            .map { LibraryImport.decodeEntities($0).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        return String(cleanTitle(raw, site: site, host: host).prefix(120))
    }

    static func cleanTitle(_ raw: String, site: String?, host: String) -> String {
        var t = raw
        let hostWord = host.lowercased().replacingOccurrences(of: "www.", with: "").components(separatedBy: ".").first ?? ""
        for _ in 0..<3 {
            guard let range = t.range(of: #"\s+[-|–—:·]\s+[^-|–—:·]+$"#, options: .regularExpression) else { break }
            let tail = t[range].trimmingCharacters(in: CharacterSet(charactersIn: " -|–—:·")).lowercased()
            let isSite = (!hostWord.isEmpty && tail.contains(hostWord))
                || (site.map { !$0.isEmpty && tail.contains($0.lowercased()) } ?? false)
            let isPage = tail.range(of: #"^(page|pg\.?|part)\s*\d+"#, options: .regularExpression) != nil
            guard isSite || isPage else { break }
            t.removeSubrange(range)
        }
        t = t.replacingOccurrences(of: #"\s*\((page|pg\.?)\s*\d+[^)]*\)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The author's name: a meta author tag, the page's structured data, or a link to an author page.
    public static func author(html: String) -> String {
        let candidates: [String?] = [
            LibraryImport.firstMatch(#"<meta[^>]+name=["']author["'][^>]+content=["']([^"']+)["']"#, in: html),
            LibraryImport.firstMatch(#"<meta[^>]+content=["']([^"']+)["'][^>]+name=["']author["']"#, in: html),
            LibraryImport.firstMatch(#""author"\s*:\s*\{[^}]*?"name"\s*:\s*"([^"]+)""#, in: html),
            LibraryImport.firstMatch(#""author"\s*:\s*\[\s*\{[^}]*?"name"\s*:\s*"([^"]+)""#, in: html),
            LibraryImport.firstMatch(#"(?s)<a\b[^>]*rel=["']author["'][^>]*>(.*?)</a>"#, in: html),
            LibraryImport.firstMatch(#"(?s)<a\b[^>]*href=["'][^"']*/(?:authors?|users?|members?)/[^"']*["'][^>]*>(.*?)</a>"#, in: html),
            LibraryImport.firstMatch(#"(?s)<a\b[^>]*href=["'][^"']*memberpage\.php[^"']*["'][^>]*>(.*?)</a>"#, in: html),
        ]
        for raw in candidates.compactMap({ $0 }) {
            let name = LibraryImport.decodeEntities(raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty || name.count > 80 || name.lowercased().hasPrefix("http") { continue }
            return name
        }
        return ""
    }

    // MARK: More pages

    struct Link: Equatable {
        var url: URL
        var text: String
        var relNext: Bool
    }

    static func links(html: String, base: URL) -> [Link] {
        guard let regex = try? NSRegularExpression(pattern: "(?is)<a\\b([^>]*)>(.*?)</a>") else { return [] }
        let ns = html as NSString
        var out: [Link] = []
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let attributes = ns.substring(with: match.range(at: 1))
            guard let href = LibraryImport.firstMatch(#"href\s*=\s*["']([^"']+)["']"#, in: attributes) else { continue }
            let decoded = LibraryImport.decodeEntities(href)
            guard let url = URL(string: decoded, relativeTo: base)?.absoluteURL, url.scheme?.lowercased() == "https" else { continue }
            let text = LibraryImport.decodeEntities(ns.substring(with: match.range(at: 2))
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let titleAttribute = LibraryImport.firstMatch(#"(?:title|aria-label)\s*=\s*["']([^"']+)["']"#, in: attributes) ?? ""
            let rel = LibraryImport.firstMatch(#"rel\s*=\s*["']([^"']+)["']"#, in: attributes)?.lowercased() ?? ""
            out.append(Link(url: url, text: text.isEmpty ? titleAttribute : text,
                            relNext: rel.split(separator: " ").contains("next")))
        }
        return out
    }

    static func sameSite(_ a: URL, _ b: URL) -> Bool {
        func bare(_ u: URL) -> String { (u.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "") }
        return bare(a) == bare(b)
    }

    static func basePath(_ url: URL) -> String {
        var path = firstPage(url).path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The page number a link points to, when it is another page of this same story.
    static func pageNumber(_ url: URL, story: URL) -> Int? {
        guard sameSite(url, story), basePath(url) == basePath(story) else { return nil }
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if let item = parts?.queryItems?.first(where: { pageKeys.contains($0.name.lowercased()) }),
           let n = item.value.flatMap(Int.init) { return n }
        if let match = LibraryImport.firstMatch(#"/page/(\d+)/?$"#, in: url.path), let n = Int(match) { return n }
        return nil
    }

    /// Numbered page links (2, 3 …) of this story, with any skipped numbers between filled in from the same
    /// pattern (a pager that shows "1 2 3 … 9").
    static func numbered(_ links: [Link], page: URL) -> [Int: URL] {
        var found: [Int: URL] = [:]
        for link in links {
            guard let n = pageNumber(link.url, story: page), n >= 2, n <= maxPages else { continue }
            if found[n] == nil {
                var parts = URLComponents(url: link.url, resolvingAgainstBaseURL: false)
                parts?.fragment = nil
                found[n] = parts?.url ?? link.url
            }
        }
        guard let top = found.keys.max(), let sample = found[top] else { return found }
        for n in 2..<(top + 1) where found[n] == nil {
            if let filled = withPage(sample, number: n, story: page) { found[n] = filled }
        }
        return found
    }

    /// A page link rewritten to page `number`.
    static func withPage(_ url: URL, number: Int, story: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if var items = parts.queryItems, let index = items.firstIndex(where: { pageKeys.contains($0.name.lowercased()) }) {
            items[index].value = String(number)
            parts.queryItems = items
            return parts.url
        }
        if let range = parts.path.range(of: #"/page/\d+"#, options: .regularExpression) {
            parts.path.replaceSubrange(range, with: "/page/\(number)")
            return parts.url
        }
        return nil
    }

    /// A "next page" link (rel=next, or a link that reads Next / Next page / › / »), on the same site. Never a
    /// next chapter or next story, which would be a different book.
    static func next(_ links: [Link], page: URL) -> URL? {
        let words: Set<String> = ["next", "next page", "next ›", "next »", "next >", "›", "»", ">", "next→", "next →"]
        for link in links where sameSite(link.url, page) && link.url != page {
            let text = link.text.lowercased().replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            if text.contains("chapter") || text.contains("story") || text.contains("part") || text.contains("series") { continue }
            if link.relNext || words.contains(text) { return link.url }
        }
        return nil
    }

    // MARK: Joining pages

    /// Walks the pages: which page to fetch next, given what has been read so far.
    public struct Walk: Sendable {
        public private(set) var story: URL
        private var numbered: [Int: URL] = [:]
        private var nextLink: URL?
        private var fetched: Set<String> = []
        private var nextNumber = 2
        public private(set) var pages = 1

        public init(story: URL, first: Page) {
            self.init(story: story, numbered: first.numberedPages, next: first.next)
        }

        /// For any paged thing (a comic gallery too): page 1's numbered page links and next link.
        public init(story: URL, numbered: [Int: URL], next: URL?) {
            self.story = story
            fetched.insert(Self.key(story))
            take(numbered: numbered, next: next)
        }

        static func key(_ url: URL) -> String {
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            parts?.fragment = nil
            var s = parts?.url?.absoluteString ?? url.absoluteString
            while s.hasSuffix("/") { s.removeLast() }
            return s.lowercased().replacingOccurrences(of: "://www.", with: "://")
        }

        /// How many pages the story says it has, when it numbers them (for "Page 2 of 7").
        public var knownTotal: Int? { numbered.keys.max() }

        public mutating func take(_ page: Page) {
            take(numbered: page.numberedPages, next: page.next)
        }

        public mutating func take(numbered more: [Int: URL], next: URL?) {
            for (n, url) in more where numbered[n] == nil { numbered[n] = url }
            nextLink = next
        }

        /// The next page to fetch, or nil when the story is complete (or `limit` pages are reached).
        public mutating func nextPage(limit: Int = StoryLink.maxPages) -> URL? {
            guard pages < limit else { return nil }
            if !numbered.isEmpty {
                while let url = numbered[nextNumber] {
                    nextNumber += 1
                    if fetched.insert(Self.key(url)).inserted { pages += 1; return url }
                }
                return nil
            }
            guard let url = nextLink, fetched.insert(Self.key(url)).inserted else { return nil }
            nextLink = nil
            pages += 1
            return url
        }
    }

    /// All the pages as one text. A short line repeated on every page (a heading, a "continued" note) is kept once.
    public static func join(_ pages: [[String]]) -> String {
        var seen: Set<String> = []
        var out: [String] = []
        for (index, page) in pages.enumerated() {
            for paragraph in page {
                let key = paragraph.lowercased()
                let short = paragraph.split(whereSeparator: \.isWhitespace).count < 40
                if index > 0 && short && seen.contains(key) { continue }
                seen.insert(key)
                out.append(paragraph)
            }
        }
        return out.joined(separator: "\n\n")
    }

    /// The book to save: the first page's title and author, the joined text.
    public static func book(pages: [Page], url: URL) throws -> LibraryImport.Book {
        guard let first = pages.first else { throw LibraryImport.Problem.noText }
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "")
        return try LibraryImport.finish(title: first.title, author: first.author, text: join(pages.map(\.paragraphs)),
                                        fallbackTitle: host.isEmpty ? "Story from the web" : host, minWords: minWords)
    }
}

import Foundation

/// A web page he sends her from the + menu (Link) or Share > Hope, when "Read links I send" is on (off by
/// default). The app fetches only that one page; this turns its HTML into a title and a short opening for her
/// turn note, so she can talk about it. Nothing is fetched here, and nothing about him is sent.
public enum LinkPage {
    /// Largest page read.
    public static let maxBytes = 3 * 1024 * 1024
    /// Most words of the page that go into her note.
    public static let excerptWords = 350
    /// How long she keeps the page in mind.
    public static let keepHours: Double = 2

    /// Only plain https links to a real host count. No logins (user:pass@), no local addresses.
    public static func readableURL(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        var candidate = text
        if !candidate.lowercased().hasPrefix("http://") && !candidate.lowercased().hasPrefix("https://") {
            candidate = "https://" + candidate
        }
        guard var parts = URLComponents(string: candidate), let host = parts.host?.lowercased(),
              host.contains("."), parts.user == nil, parts.password == nil else { return nil }
        if host == "localhost" || host.hasSuffix(".local") || isIPAddress(host) { return nil }
        parts.scheme = "https"
        parts.fragment = nil
        return parts.url
    }

    static func isIPAddress(_ host: String) -> Bool {
        host.range(of: #"^[0-9.]+$"#, options: .regularExpression) != nil || host.contains(":")
    }

    /// The page's title: og:title, then <title>, then the host.
    public static func title(fromHTML html: String, host: String) -> String {
        let og = LibraryImport.firstMatch(#"<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']"#, in: html)
        let tag = LibraryImport.firstMatch(#"<title[^>]*>([^<]+)</title>"#, in: html)
        let raw = [og, tag].compactMap { $0 }.first { !$0.isEmpty } ?? host
        let decoded = LibraryImport.decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(decoded.prefix(120))
    }

    /// The readable paragraphs: navigation, menus and footers go, and short scraps (buttons, links) are dropped.
    public static func paragraphs(fromHTML html: String) -> [String] {
        var t = html
        for pattern in ["(?is)<nav\\b.*?</nav>", "(?is)<footer\\b.*?</footer>", "(?is)<header\\b.*?</header>",
                        "(?is)<aside\\b.*?</aside>", "(?is)<form\\b.*?</form>", "(?is)<noscript\\b.*?</noscript>"] {
            t = t.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        if let main = LibraryImport.firstMatch("(?is)<article\\b[^>]*>(.*?)</article>", in: t), main.count > 400 {
            t = main
        }
        return LibraryImport.plainText(fromHTML: t)
            .components(separatedBy: "\n\n")
            .map { $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { $0.split(whereSeparator: \.isWhitespace).count >= 8 }
    }

    /// The opening of the page, about `words` words, leaving out anything the adult-only rule flags.
    public static func excerpt(_ paragraphs: [String], words: Int = excerptWords) -> String {
        var picked: [String] = []
        var count = 0
        for p in paragraphs where count < words {
            if LibraryImport.sexualizesMinor(p) || ChildrenGuard.blocksText(p) { continue }
            picked.append(p)
            count += p.split(whereSeparator: \.isWhitespace).count
        }
        let all = picked.joined(separator: " ").split(whereSeparator: \.isWhitespace)
        return all.prefix(words).joined(separator: " ")
    }

    /// The line in her note. Nil when the page gave nothing readable.
    public static func noteLine(title: String, host: String, excerpt: String) -> String? {
        guard !excerpt.isEmpty else { return nil }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return "He sent her a web page to read and talk about: \"\(name.isEmpty ? host : name)\" (\(host)). "
            + "What it says: \"\(excerpt)\" Talk about it in her own words; don't recite it."
    }

    /// What he sees in the chat as his message when he sends a page.
    public static func chatText(title: String, url: URL) -> String {
        "Read this: \(title)\n\(url.absoluteString)"
    }

    /// Her note when he sends her a book for her library: its title and opening.
    public static func bookLine(title: String, author: String, opening: String) -> String {
        var line = "He just put the book \"\(title)\"" + (author.isEmpty ? "" : " by \(author)")
            + " in HER library, for her to read."
        if !opening.isEmpty { line += " How it opens: \"\(opening)\"" }
        return line
    }
}

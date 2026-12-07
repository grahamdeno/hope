import Foundation

/// Books he brings into the Literature shelf: his own DRM-free EPUB, TXT (and PDF, whose text the app
/// pulls out with PDFKit), and public-domain classics from Project Gutenberg (Gutendex search). Everything
/// is read on the phone and kept in the on-device store. Importing and reading a file works like any
/// ordinary reader app: no content screening. The adult-only rule applies only where book text is fed to
/// her AI (`passage`, `LinkPage.excerpt`) and to stories he pastes onto her shelf (`pasted`).
public enum LibraryImport {
    /// Largest file read (PDF, EPUB or TXT).
    public static let maxFileBytes = 60 * 1024 * 1024
    /// Most characters kept from one book.
    public static let maxCharacters = 4_000_000
    /// More than this share of flagged paragraphs and the book is not kept at all.
    public static let refuseShare = 0.02

    public enum Problem: Error, Equatable {
        case tooBig
        case notABook
        case noText
        case refused
    }

    public struct Book: Equatable, Sendable {
        public var title: String
        public var author: String
        public var text: String
        /// Paragraphs left out under the adult-only rule.
        public var leftOut: Int
        public init(title: String, author: String, text: String, leftOut: Int = 0) {
            self.title = title
            self.author = author
            self.text = text
            self.leftOut = leftOut
        }
    }

    // MARK: The adult-only rule

    /// A paragraph that names a minor (or an age under 18) together with a sexual word.
    public static func sexualizesMinor(_ paragraph: String) -> Bool {
        guard ImagePrompt.mentionsMinorTerms(paragraph, countBaby: false) else { return false }
        return ChildrenGuard.containsAny(ChildrenGuard.normalized(paragraph), ChildrenGuard.sexualTerms)
    }

    /// Leaves out every flagged paragraph. Throws `refused` when there are too many to be a stray line.
    public static func adultOnly(_ book: Book) throws -> Book {
        let paragraphs = book.text.components(separatedBy: "\n\n")
        var kept: [String] = []
        var dropped = 0
        for paragraph in paragraphs {
            if sexualizesMinor(paragraph) { dropped += 1 } else { kept.append(paragraph) }
        }
        if dropped > 0, Double(dropped) / Double(max(paragraphs.count, 1)) > refuseShare { throw Problem.refused }
        if sexualizesMinor(book.title) { throw Problem.refused }
        var result = book
        result.text = kept.joined(separator: "\n\n")
        result.leftOut = dropped
        return result
    }

    /// The title, author and text cleaned up (layout only, no content checks); what the app saves.
    public static func finish(title: String, author: String, text: String, fallbackTitle: String, minWords: Int = 50) throws -> Book {
        var body = tidy(text)
        guard body.split(whereSeparator: \.isWhitespace).count >= minWords else { throw Problem.noText }
        if body.count > maxCharacters { body = String(body.prefix(maxCharacters)) }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return Book(title: String((cleanTitle.isEmpty ? fallbackTitle : cleanTitle).prefix(120)),
                    author: String(author.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)),
                    text: body)
    }

    /// The title a pasted story gets when he leaves it empty, or when his title can't be kept.
    public static let pastedTitle = "Pasted story"

    /// A story he pastes onto her shelf: the same tidy-up and adult-only rule as a book, a much lower
    /// length floor, and every paragraph that names someone on his "Never mention" list (or puts family
    /// with a sexual or illegal word, `ChildrenGuard.blocksText`) left out and counted in `leftOut`.
    public static func pasted(title: String, text: String) throws -> Book {
        var book = try adultOnly(finish(title: title, author: "", text: text, fallbackTitle: pastedTitle, minWords: 5))
        let paragraphs = book.text.components(separatedBy: "\n\n")
        let kept = paragraphs.filter { !ChildrenGuard.blocksText($0) }
        guard !kept.isEmpty else { throw Problem.noText }
        book.leftOut += paragraphs.count - kept.count
        book.text = kept.joined(separator: "\n\n")
        if ChildrenGuard.blocksText(book.title) { book.title = pastedTitle }
        return book
    }

    /// Paragraphs separated by one blank line, no runs of spaces, no page furniture lines of only a number.
    public static func tidy(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        t = t.replacingOccurrences(of: "\u{00A0}", with: " ")
        t = t.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "(?m)^ *[0-9]{1,4} *$", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Plain text

    public static func text(fromTXT data: Data) throws -> String {
        guard data.count <= maxFileBytes else { throw Problem.tooBig }
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .windowsCP1252) { return s }
        if let s = String(data: data, encoding: .isoLatin1) { return s }
        throw Problem.notABook
    }

    /// Project Gutenberg's text without its licence header and footer.
    public static func stripGutenberg(_ raw: String) -> String {
        var text = raw
        if let start = text.range(of: "\\*\\*\\* ?START OF (THE|THIS) PROJECT GUTENBERG EBOOK[^\\n]*\\n", options: [.regularExpression, .caseInsensitive]) {
            text = String(text[start.upperBound...])
        }
        if let end = text.range(of: "\\*\\*\\* ?END OF (THE|THIS) PROJECT GUTENBERG EBOOK", options: [.regularExpression, .caseInsensitive]) {
            text = String(text[..<end.lowerBound])
        }
        // Gutenberg wraps lines at about 70 characters; join wrapped lines back into paragraphs.
        let paragraphs = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        return paragraphs.map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n\n")
    }

    // MARK: EPUB (a zip of XHTML chapters)

    public static func epub(_ data: Data) throws -> (title: String, author: String, text: String) {
        guard data.count <= maxFileBytes else { throw Problem.tooBig }
        let entries: [ZipDirectory.Entry]
        do { entries = try ZipDirectory.files(data, maxEntryBytes: 20 * 1024 * 1024) } catch { throw Problem.notABook }
        var byName: [String: ZipDirectory.Entry] = [:]
        for entry in entries { byName[entry.name] = entry }
        func read(_ name: String) -> String? {
            guard let entry = byName[name] ?? byName[name.removingPercentEncoding ?? name],
                  let bytes = ZipDirectory.bytes(entry, in: data) else { return nil }
            return String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1)
        }
        guard let container = read("META-INF/container.xml"),
              let opfPath = firstMatch("full-path\\s*=\\s*\"([^\"]+)\"", in: container),
              let opf = read(opfPath) else { throw Problem.notABook }
        let base = opfPath.contains("/") ? String(opfPath[..<opfPath.lastIndex(of: "/")!]) + "/" : ""
        var manifest: [String: String] = [:]
        for item in allMatches("<item\\b[^>]*>", in: opf) {
            if let id = firstMatch("\\bid\\s*=\\s*\"([^\"]+)\"", in: item), let href = firstMatch("\\bhref\\s*=\\s*\"([^\"]+)\"", in: item) {
                manifest[id] = href
            }
        }
        let spine = allMatches("<itemref\\b[^>]*>", in: opf).compactMap { firstMatch("\\bidref\\s*=\\s*\"([^\"]+)\"", in: $0) }
        var chapters: [String] = []
        var total = 0
        for id in spine {
            guard let href = manifest[id], let html = read(resolve(base + href)) else { continue }
            let text = plainText(fromHTML: html)
            if text.isEmpty { continue }
            chapters.append(text)
            total += text.count
            if total > maxCharacters { break }
        }
        guard !chapters.isEmpty else { throw Problem.noText }
        let title = firstMatch("<dc:title[^>]*>([^<]+)</dc:title>", in: opf).map(decodeEntities) ?? ""
        let author = firstMatch("<dc:creator[^>]*>([^<]+)</dc:creator>", in: opf).map(decodeEntities) ?? ""
        return (title, author, chapters.joined(separator: "\n\n"))
    }

    /// "OEBPS/Text/../ch1.xhtml#x" → "OEBPS/ch1.xhtml".
    static func resolve(_ path: String) -> String {
        let noFragment = path.split(separator: "#", maxSplits: 1).first.map(String.init) ?? path
        var parts: [String] = []
        for part in noFragment.split(separator: "/") {
            if part == ".." { if !parts.isEmpty { parts.removeLast() } } else if part != "." { parts.append(String(part)) }
        }
        return parts.joined(separator: "/")
    }

    /// XHTML to paragraphs: block ends become blank lines, tags go, entities are decoded.
    public static func plainText(fromHTML html: String) -> String {
        var t = html
        for pattern in ["(?is)<head\\b.*?</head>", "(?is)<script\\b.*?</script>", "(?is)<style\\b.*?</style>"] {
            t = t.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        t = t.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        t = t.replacingOccurrences(of: "(?i)</(p|div|h[1-6]|li|blockquote|section|tr)>", with: "\n\n", options: .regularExpression)
        t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        t = decodeEntities(t)
        t = t.replacingOccurrences(of: "[ \\t]*\\n[ \\t]*", with: "\n", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ text: String) -> String {
        var t = text
        let named = ["&nbsp;": " ", "&quot;": "\"", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&mdash;": "—", "&ndash;": "–",
                     "&hellip;": "…", "&rsquo;": "’", "&lsquo;": "‘", "&rdquo;": "”", "&ldquo;": "“"]
        for (key, value) in named { t = t.replacingOccurrences(of: key, with: value) }
        if let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            let ns = t as NSString
            var out = ""
            var last = 0
            for match in regex.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
                let hex = ns.substring(with: match.range(at: 1)) == "x"
                let digits = ns.substring(with: match.range(at: 2))
                if let code = UInt32(digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                    out.unicodeScalars.append(scalar)
                }
                last = match.range.location + match.range.length
            }
            out += ns.substring(from: last)
            t = out
        }
        return t.replacingOccurrences(of: "&amp;", with: "&")
    }

    static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
              match.numberOfRanges > 1 else { return nil }
        return (text as NSString).substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    // MARK: Project Gutenberg (Gutendex search)

    public struct GutendexPage: Codable, Sendable {
        public var results: [Work]?
        public struct Work: Codable, Sendable, Identifiable {
            public var id: Int
            public var title: String?
            public var authors: [Person]?
            public var formats: [String: String]?
            public var languages: [String]?
            public struct Person: Codable, Sendable { public var name: String? }

            public var author: String {
                authors?.compactMap(\.name).first ?? ""
            }

            /// The plain-text file on gutenberg.org, preferring UTF-8. Only gutenberg.org links count.
            public var textURL: URL? {
                let keys = (formats ?? [:]).keys.filter { $0.hasPrefix("text/plain") }
                    .sorted { ($0.contains("utf-8") ? 0 : 1) < ($1.contains("utf-8") ? 0 : 1) }
                for key in keys {
                    if let raw = formats?[key], let url = URL(string: raw), url.scheme == "https" || url.scheme == "http",
                       let host = url.host, host == "gutenberg.org" || host.hasSuffix(".gutenberg.org") {
                        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
                        parts?.scheme = "https"
                        return parts?.url
                    }
                }
                return nil
            }
        }
    }

    // MARK: Reading along with her

    /// Most words of the passage he's at that go into her note.
    public static let alongWords = 120

    /// The end of what he's read so far, about `alongWords` words, never a passage the adult-only rule flags.
    public static func passage(paragraphs: [String], upTo index: Int, words: Int = alongWords) -> String {
        guard !paragraphs.isEmpty else { return "" }
        let end = min(max(index, 0), paragraphs.count - 1)
        var picked: [String] = []
        var count = 0
        var i = end
        while i >= 0, count < words {
            let p = paragraphs[i]
            if !sexualizesMinor(p) && !ChildrenGuard.blocksText(p) {
                picked.insert(p, at: 0)
                count += p.split(whereSeparator: \.isWhitespace).count
            }
            i -= 1
        }
        let all = picked.joined(separator: " ").split(whereSeparator: \.isWhitespace)
        return all.suffix(words).joined(separator: " ")
    }

    public static func alongLine(title: String, author: String, passage: String) -> String? {
        let t = WorldContext.clean(title)
        guard !t.isEmpty else { return nil }
        var line = "He's reading \(t)" + (author.isEmpty ? "" : " by " + WorldContext.clean(author)) + " in Hope and wants to talk about it."
        if !passage.isEmpty { line += " Where he is now: \"\(passage)\"" }
        return line
    }
}

/// Simple steering for the stories she writes: tone, heat and point of view, put in front of his request.
extension EroticLiterature {
    public enum Tone: String, CaseIterable, Sendable { case any = "Any", tender = "Tender", playful = "Playful", passionate = "Passionate", slowBurn = "Slow burn" }
    public enum Heat: String, CaseIterable, Sendable { case any = "Any", suggestive = "Suggestive", steamy = "Steamy", explicit = "Explicit" }
    public enum Voice: String, CaseIterable, Sendable {
        case any = "Any", first = "First person", third = "Third person", guided = "She walks me through it"
    }

    /// "Tone: tender. Heat: steamy. Told in first person. " + his request. The choices go first so the
    /// request cap never clips them.
    public static func steered(_ request: String, tone: Tone, heat: Heat, voice: Voice) -> String {
        var lead: [String] = []
        if tone != .any { lead.append("Tone: \(tone.rawValue.lowercased()).") }
        if heat != .any { lead.append("Heat: \(heat.rawValue.lowercased()).") }
        if voice != .any, voice != .guided { lead.append("Told in the \(voice.rawValue.lowercased()).") }
        let ask = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let steered = lead.isEmpty ? ask : lead.joined(separator: " ") + " " + ask
        // Guided goes first, so the saved request says the story is guided (see `isGuided`).
        return voice == .guided ? guidedTag + " " + steered : steered
    }
}

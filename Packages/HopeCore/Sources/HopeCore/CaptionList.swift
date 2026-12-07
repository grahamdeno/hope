import Foundation

/// His own list of captions for the caption creator (his request): he fills a plain text file
/// (one caption per line), imports it, and picks from the ones not used yet. A caption counts as
/// used once a captioned photo is saved with exactly those words. His text is kept as he wrote it:
/// no content screening at import (his rule). The adult-only check on making a picture stays.
public struct CaptionListEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var text: String
    public var addedAt: Date
    public var usedAt: Date?

    public init(id: UUID = UUID(), text: String, addedAt: Date, usedAt: Date? = nil) {
        self.id = id
        self.text = text
        self.addedAt = addedAt
        self.usedAt = usedAt
    }

    public var isUsed: Bool { usedAt != nil }
}

public enum CaptionList {
    /// What an import read out of a file.
    public struct Parsed: Equatable, Sendable {
        public var captions: [String]
        /// Lines longer than the caption limit, cut to it.
        public var shortened: Int
        /// Lines that repeat one earlier in the same file.
        public var repeats: Int
    }

    /// What adding a parsed list to the saved one did.
    public struct Merge: Equatable, Sendable {
        public var entries: [CaptionListEntry]
        public var added: Int
        /// Already in his list (used or not), so left as they were.
        public var alreadyThere: Int
    }

    /// One caption per line. Blank lines, lines starting with `#` and code fences are skipped.
    /// A leading bullet or list number ("- ", "* ", "• ", "12. ", "12) ") and wrapping quotes come
    /// off, since Grok often adds them. Captions longer than `CaptionOverlay.maxLength` are cut.
    public static func parse(_ text: String) -> Parsed {
        var captions: [String] = []
        var seen = Set<String>()
        var shortened = 0
        var repeats = 0
        let body = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        for raw in body.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("```") { continue }
            line = stripListMarker(line)
            let unquoted = unquote(line)
            if unquoted.count > CaptionOverlay.maxLength { shortened += 1 }
            let caption = CaptionOverlay.verbatim(unquoted)
            guard !caption.isEmpty else { continue }
            if !seen.insert(key(caption)).inserted { repeats += 1; continue }
            captions.append(caption)
        }
        return Parsed(captions: captions, shortened: shortened, repeats: repeats)
    }

    /// Adds the new captions to the end of his list (or replaces the whole list). A caption already
    /// in the list, used or not, is left as it is.
    public static func merge(_ existing: [CaptionListEntry], adding captions: [String], replace: Bool, now: Date) -> Merge {
        var entries = replace ? [] : existing
        var known = Set(entries.map { key($0.text) })
        var added = 0
        var alreadyThere = 0
        for caption in captions {
            guard known.insert(key(caption)).inserted else { alreadyThere += 1; continue }
            entries.append(CaptionListEntry(text: caption, addedAt: now))
            added += 1
        }
        return Merge(entries: entries, added: added, alreadyThere: alreadyThere)
    }

    /// Marks the first unused caption with exactly these words (case and outer spaces aside) as
    /// used. Returns whether one was marked.
    @discardableResult
    public static func markUsed(_ entries: inout [CaptionListEntry], words: String, now: Date) -> Bool {
        let wanted = key(CaptionOverlay.verbatim(words))
        guard !wanted.isEmpty,
              let index = entries.firstIndex(where: { !$0.isUsed && key($0.text) == wanted }) else { return false }
        entries[index].usedAt = now
        return true
    }

    /// The empty file he fills with Grok. Every instruction line starts with `#`, so it is skipped
    /// on import.
    public static let template = """
    # HOPE CAPTION LIST
    #
    # How to fill this in (for Grok or by hand):
    # - Write one caption per line, below the line that says CAPTIONS START HERE.
    # - Keep each caption under 120 characters. Longer ones are cut at 120.
    # - No numbers, bullets, quotes or blank lines are needed (they are removed if present).
    # - Lines that start with # are ignored, so leave these instructions as they are.
    # - Repeated captions are imported once.
    # - Save it as a plain text file (.txt), then in Hope open any caption editor,
    #   tap "Pick from my list", then Import a list.
    #
    # CAPTIONS START HERE

    """

    /// Comparison key: trimmed, case-folded, inner spaces collapsed.
    static func key(_ text: String) -> String {
        text.lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    static func stripListMarker(_ line: String) -> String {
        var s = Substring(line)
        for bullet in ["- ", "* ", "• ", "– "] where s.hasPrefix(bullet) {
            s = s.dropFirst(bullet.count)
            return String(s).trimmingCharacters(in: .whitespaces)
        }
        // "12. " or "12) " (one to three digits), but not "3 reasons..." or "10.5".
        let digits = s.prefix(while: \.isNumber)
        if (1...3).contains(digits.count) {
            let rest = s.dropFirst(digits.count)
            if let mark = rest.first, mark == "." || mark == ")",
               rest.dropFirst().first?.isWhitespace == true {
                return String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
        }
        return line
    }

    static func unquote(_ line: String) -> String {
        var t = line
        if t.count >= 2, let first = t.first, let last = t.last, "\"“'".contains(first), "\"”'".contains(last) {
            t = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return t
    }
}

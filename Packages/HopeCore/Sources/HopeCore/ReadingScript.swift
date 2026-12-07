import Foundation

/// What she reads, line by line (Graham, 2026-12-07): one sentence per line, each with the words she
/// says (cleaned for speech) and the quiet after it. The same lines are read live and prepared ahead
/// overnight, so the lit sentence, a tapped word and the 15 s / 30 s skips all work per sentence.
///
/// Text prep any voice engine benefits from: pauses at sentence ends, longer at paragraph ends and
/// scene breaks; dashes and ellipses made into pauses; all-capital words read as words, not letters;
/// and his own "Say it like" list (a word, and how she should say it).
public enum ReadingScript {
    /// Bumped when the lines or pauses change, so prepared audio is made again.
    public static let version = 1

    /// The longest line; a longer sentence is cut at a comma or space.
    public static let maxLineCharacters = 400

    public struct Line: Codable, Equatable, Sendable {
        /// What she says.
        public var text: String
        /// The reader block it belongs to.
        public var block: Int
        /// Where it sits in its paragraph, in characters (empty for words that aren't on the page).
        public var lower: Int
        public var upper: Int
        /// Seconds of quiet after it.
        public var pauseAfter: Double

        public var range: Range<Int> { lower..<max(lower, upper) }

        public init(text: String, block: Int, range: Range<Int> = 0..<0, pauseAfter: Double = 0) {
            self.text = text
            self.block = block
            self.lower = range.lowerBound
            self.upper = range.upperBound
            self.pauseAfter = pauseAfter
        }
    }

    /// One entry of his "Say it like" list: `word` is read as `say`.
    public struct SayLike: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        public var word: String
        public var say: String

        public init(id: UUID = UUID(), word: String, say: String) {
            self.id = id
            self.word = word
            self.say = say
        }
    }

    // MARK: Pauses

    public static let sentencePause = 0.25
    public static let questionPause = 0.3
    public static let trailingPause = 0.55
    public static let dashPause = 0.35
    public static let colonPause = 0.3
    public static let clausePause = 0.12
    public static let paragraphPause = 0.7
    public static let sceneBreakPause = 1.8
    /// A little more when the line moves into or out of spoken words (quotes).
    public static let dialogueTurnPause = 0.15

    /// The quiet after a line ending in `text`.
    static func endPause(_ text: String) -> Double {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " \"'”’)"))
        guard let last = trimmed.last else { return sentencePause }
        if trimmed.hasSuffix("...") || last == "…" { return trailingPause }
        switch last {
        case "?", "!": return questionPause
        case ".": return sentencePause
        case "—", "–", "-": return dashPause
        case ":": return colonPause
        case ";", ",": return clausePause
        default: return clausePause
        }
    }

    static func isDialogue(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        return "\"“'‘".contains(first)
    }

    // MARK: Lines

    /// Every line of `blocks`, in order.
    public static func lines(_ blocks: [StoryLayout.Block], sayLike: [SayLike] = []) -> [Line] {
        var out: [Line] = []
        for (index, block) in blocks.enumerated() {
            switch block {
            case .sceneBreak:
                if !out.isEmpty { out[out.count - 1].pauseAfter = max(out[out.count - 1].pauseAfter, sceneBreakPause) }
            case .paragraph(let text):
                let chars = Array(text)
                let ranges = lineRanges(chars)
                for (n, range) in ranges.enumerated() {
                    let original = String(chars[range])
                    let spoken = clean(original, sayLike: sayLike)
                    guard !spoken.isEmpty else { continue }
                    var pause = endPause(original)
                    if n == ranges.count - 1 { pause = max(pause, paragraphPause) }
                    if n + 1 < ranges.count, isDialogue(original) != isDialogue(String(chars[ranges[n + 1]])) {
                        pause += dialogueTurnPause
                    }
                    out.append(Line(text: spoken, block: index, range: range, pauseAfter: pause))
                }
            }
        }
        return out
    }

    /// The sentences of a paragraph, each at most `limit` characters (a longer one is cut after a
    /// comma, semicolon or dash, else at a space).
    public static func lineRanges(_ chars: [Character], limit: Int = maxLineCharacters) -> [Range<Int>] {
        guard let span = ReadAloudPlan.trimmed(chars, 0..<chars.count) else { return [] }
        var out: [Range<Int>] = []
        for sentence in ReadAloudPlan.sentenceRanges(chars, in: span) {
            guard var rest = ReadAloudPlan.trimmed(chars, sentence) else { continue }
            while rest.count > limit {
                let window = rest.lowerBound..<(rest.lowerBound + limit)
                let soft = window.last { i in i > rest.lowerBound + limit / 3 && ",;—–".contains(chars[i]) && i + 1 < rest.upperBound }
                    .map { $0 + 1 }
                let space = window.last { i in chars[i] == " " && i > rest.lowerBound }
                let cut = soft ?? space ?? window.upperBound
                if let piece = ReadAloudPlan.trimmed(chars, rest.lowerBound..<cut) { out.append(piece) }
                guard let next = ReadAloudPlan.trimmed(chars, cut..<rest.upperBound) else { rest = rest.upperBound..<rest.upperBound; break }
                rest = next
            }
            if !rest.isEmpty { out.append(rest) }
        }
        return out
    }

    /// The words she says for `text`: his "Say it like" list, dashes and ellipses as pauses, capitals
    /// read as words, then the usual speech cleanup (no stage directions, links or emoji).
    public static func clean(_ text: String, sayLike: [SayLike] = []) -> String {
        var s = text
        for entry in sayLike {
            let word = entry.word.trimmingCharacters(in: .whitespaces)
            let say = entry.say.trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty, !say.isEmpty else { continue }
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: word) + "(?![\\p{L}\\p{N}])"
            s = s.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: say),
                                       options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "...", with: "…")
        s = s.replacingOccurrences(of: #"\s*[—–]\s*"#, with: ", ", options: .regularExpression)
        s = s.replacingOccurrences(of: " & ", with: " and ")
        s = unshout(s)
        s = s.replacingOccurrences(of: #",\s*([.!?…])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^\s*,\s*"#, with: "", options: .regularExpression)
        return HerVoice.spokenText(s)
    }

    /// Words of four or more capital letters ("STOP") read as words: Kokoro spells capitals out.
    static func unshout(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\b[A-Z]{4,}\b"#) else { return text }
        let ns = text as NSString
        var out = text
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let word = ns.substring(with: match.range)
            guard let range = Range(match.range, in: out) else { continue }
            out.replaceSubrange(range, with: word.prefix(1) + word.dropFirst().lowercased())
        }
        return out
    }

    // MARK: Finding a line

    /// The line holding character `offset` of reader block `block`, or the next line after it.
    public static func lineIndex(_ lines: [Line], block: Int, offset: Int) -> Int? {
        if let hit = lines.firstIndex(where: { $0.block == block && $0.range.contains(offset) }) { return hit }
        return lines.firstIndex { ($0.block == block && $0.lower >= offset) || $0.block > block }
    }

    /// The first line at or after reader block `block`.
    public static func firstLine(_ lines: [Line], atOrAfter block: Int) -> Int? {
        lines.firstIndex { $0.block >= block }
    }

    /// Where reading lands `seconds` away (negative goes back) from `elapsed` seconds into line
    /// `index`, given each line's length in seconds (speech plus its quiet). Going back it lands on
    /// the line holding that moment; going forward always on a later line. Nil past the end.
    public static func seek(durations: [Double], from index: Int, elapsed: Double, seconds: Double) -> Int? {
        guard durations.indices.contains(index) else { return nil }
        var start = 0.0
        var starts: [Double] = []
        starts.reserveCapacity(durations.count)
        for d in durations { starts.append(start); start += max(0, d) }
        let target = starts[index] + max(0, elapsed) + seconds
        if target <= 0 { return 0 }
        guard target < start else { return nil }
        let hit = (starts.lastIndex { $0 <= target }) ?? 0
        guard seconds > 0 else { return hit }
        let ahead = max(hit, index + 1)
        return ahead < durations.count ? ahead : nil
    }

    /// Seconds a line takes, roughly, before it is made (Kokoro's pace at `speed`, plus its quiet).
    public static func estimatedSeconds(_ line: Line, speed: Float = 1) -> Double {
        ReadAloudPlan.estimatedSeconds(line.text, speed: speed) + line.pauseAfter
    }

    // MARK: Sections

    /// About this many seconds of audio go in one prepared file, so a long book is ready to play
    /// part by part (what isn't made yet is read live).
    public static let sectionSeconds: Double = 300

    /// `lines` in consecutive groups of about `seconds` each, ended at a paragraph end where one is
    /// near (never longer than 1.5 times `seconds`).
    public static func sections(_ lines: [Line], seconds: Double = sectionSeconds) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = 0
        var total = 0.0
        for (i, line) in lines.enumerated() {
            total += estimatedSeconds(line)
            let paragraphEnds = i + 1 >= lines.count || lines[i + 1].block != line.block
            if (total >= seconds * 0.8 && paragraphEnds) || total >= seconds * 1.5 {
                out.append(start..<(i + 1))
                start = i + 1
                total = 0
            }
        }
        if start < lines.count { out.append(start..<lines.count) }
        return out
    }

    /// The order to make sections in: the one holding line `from` first, then the ones after it,
    /// then the ones before (he usually goes on from where he is).
    public static func sectionOrder(_ sections: [Range<Int>], from line: Int) -> [Int] {
        guard let here = sections.firstIndex(where: { $0.contains(line) }) else { return Array(sections.indices) }
        return Array(here..<sections.count) + Array(0..<here)
    }

    // MARK: Fingerprint

    /// A stable fingerprint of what the lines are made from: when it changes (the text was edited, his
    /// Say it like list, the voice or speed changed) prepared audio is made again.
    public static func fingerprint(title: String, body: String, sayLike: [SayLike], voice: String, speed: Float) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        func add(_ s: String) {
            for byte in s.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x100000001b3
            }
            hash ^= 0x1F
            hash = hash &* 0x100000001b3
        }
        add("v\(version)")
        add(title)
        add(body)
        for entry in sayLike { add(entry.word.lowercased()); add(entry.say) }
        add(voice)
        add(String(format: "%.2f", speed))
        return String(format: "%016llx", hash)
    }
}

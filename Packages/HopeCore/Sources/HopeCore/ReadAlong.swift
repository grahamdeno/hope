import Foundation

/// Following her reading on the page: the sentence she's on is lit, a tapped word moves her there,
/// and the 15 s back / 30 s forward buttons move her by time (estimated from her speaking pace,
/// since speech is made a piece at a time and only a little is made ahead).
public enum ReadAlong {
    /// A place in the text: a reader block and a character in its paragraph.
    public struct Spot: Equatable, Sendable {
        public let block: Int
        public let offset: Int

        public init(block: Int, offset: Int) {
            self.block = block
            self.offset = offset
        }
    }

    public static let backSeconds: Double = 15
    public static let forwardSeconds: Double = 30

    /// The words of a paragraph (runs without whitespace), as character ranges.
    public static func wordRanges(_ chars: [Character]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start: Int?
        for (i, ch) in chars.enumerated() {
            if ch.isWhitespace {
                if let s = start { out.append(s..<i); start = nil }
            } else if start == nil {
                start = i
            }
        }
        if let s = start { out.append(s..<chars.count) }
        return out
    }

    /// The sentence holding character `offset`, without surrounding spaces.
    public static func sentenceRange(_ chars: [Character], at offset: Int) -> Range<Int>? {
        guard !chars.isEmpty else { return nil }
        let at = max(0, min(offset, chars.count - 1))
        let sentences = ReadAloudPlan.sentenceRanges(chars, in: 0..<chars.count)
        guard let hit = sentences.first(where: { $0.contains(at) }) ?? sentences.last else { return nil }
        return ReadAloudPlan.trimmed(chars, hit)
    }

    /// The start of the word holding (or just after) character `offset`.
    public static func wordStart(_ chars: [Character], at offset: Int) -> Int {
        var i = max(0, min(offset, chars.count))
        if i < chars.count, chars[i].isWhitespace {
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            return i
        }
        while i > 0, i < chars.count, !chars[i - 1].isWhitespace { i -= 1 }
        return i
    }

    /// Where reading lands `seconds` away from `spot` (negative goes back), counting characters at
    /// her pace. It lands on the start of a sentence: going back that sentence is read whole; going
    /// forward it never lands at or before `spot` (a very long sentence lands on a word instead).
    /// Nil when going forward runs past the end.
    public static func seek(_ blocks: [StoryLayout.Block], from spot: Spot, seconds: Double, speed: Float = 1) -> Spot? {
        func chars(_ i: Int) -> [Character]? {
            guard blocks.indices.contains(i), case .paragraph(let text) = blocks[i] else { return nil }
            return Array(text)
        }
        var budget = Int((abs(seconds) * ReadAloudPlan.charactersPerSecond * Double(max(0.5, speed))).rounded())
        var block = spot.block
        var offset = spot.offset
        if seconds >= 0 {
            while true {
                let count = chars(block)?.count ?? 0
                if count - offset > budget { offset += budget; break }
                budget -= max(0, count - offset)
                guard let next = blocks.indices.first(where: { $0 > block && chars($0) != nil }) else { return nil }
                block = next
                offset = 0
            }
        } else {
            while true {
                if offset >= budget { offset -= budget; break }
                budget -= offset
                guard let previous = blocks.indices.last(where: { $0 < block && chars($0) != nil }) else {
                    offset = 0
                    break
                }
                block = previous
                offset = chars(block)?.count ?? 0
            }
        }
        guard let text = chars(block), !text.isEmpty else { return Spot(block: block, offset: 0) }
        let sentence = sentenceRange(text, at: offset)?.lowerBound ?? 0
        if seconds < 0 { return Spot(block: block, offset: sentence) }
        let past = { (o: Int) in block > spot.block || o > spot.offset }
        if past(sentence) { return Spot(block: block, offset: sentence) }
        let word = wordStart(text, at: offset)
        return Spot(block: block, offset: past(word) ? word : offset)
    }
}

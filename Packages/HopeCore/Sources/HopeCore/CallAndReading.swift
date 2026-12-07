import Foundation

/// "Call her" (Graham, 2026-12-06): a FaceTime-style screen where she speaks a short voice message
/// written for the moment. The words are written ahead, in an idle minute while Hope is open and her
/// chat model is already loaded, and turned into audio then too, so the call starts at once.
public enum CallScript {
    /// What her chat model is asked for. Neutral wording; who she is comes from his persona on the phone.
    public static let instruction = """
    He just called you and you answer with a short spoken voice message, as if on a video call. \
    Fit it to this moment: how he seems lately in the chat, the time of day, and anything in the note \
    above about his day. Two to four natural spoken sentences, under 70 words, in your own voice. \
    Only the words you say out loud: no actions in asterisks, no emoji, no stage directions, no photo, \
    no quotation marks.
    """

    /// The longest a written message waits before it is written again.
    public static let maxAge: TimeInterval = 3 * 3600
    /// How many new chat messages make a written message stale (the mood may have moved on).
    public static let maxNewMessages = 6
    /// Idle time before a message is written ahead.
    public static let idleBeforePreparing: TimeInterval = 120

    public struct Ready: Codable, Sendable, Equatable {
        public var text: String
        public var createdAt: Date
        /// Chat messages at the time it was written.
        public var chatCount: Int
        public var voiceID: String
        /// The audio file's name in the voice folder.
        public var audioFile: String?

        public init(text: String, createdAt: Date, chatCount: Int, voiceID: String, audioFile: String? = nil) {
            self.text = text
            self.createdAt = createdAt
            self.chatCount = chatCount
            self.voiceID = voiceID
            self.audioFile = audioFile
        }
    }

    /// Whether a written message still fits: recent, not many messages since, and in the voice he picked.
    public static func isFresh(_ ready: Ready?, now: Date, chatCount: Int, voiceID: String) -> Bool {
        guard let ready, !ready.text.isEmpty else { return false }
        guard now.timeIntervalSince(ready.createdAt) < maxAge, now >= ready.createdAt else { return false }
        guard chatCount - ready.chatCount < maxNewMessages else { return false }
        return ready.voiceID == voiceID
    }

    /// Her answer, cleaned to the spoken words (no quotes, actions or emoji). Nil when nothing is left.
    public static func clean(_ written: String) -> String? {
        var text = written.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'"))
        let spoken = HerVoice.spokenText(text)
        return spoken.isEmpty ? nil : spoken
    }

    /// "0:42" for the call timer.
    public static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// The slow drift of her photo on the call screen and in Picture in Picture: a zoom between 1.04
    /// and 1.16 and a small pan, one full cycle every `period` seconds. Returns the scale and the
    /// offset as a fraction of the frame (each within ±0.04).
    public static func drift(at t: TimeInterval, period: TimeInterval = 24) -> (scale: Double, dx: Double, dy: Double) {
        let phase = (t.truncatingRemainder(dividingBy: period)) / period * 2 * Double.pi
        let scale = 1.10 + 0.06 * sin(phase)
        return (scale, 0.04 * sin(phase * 0.5), 0.03 * cos(phase))
    }
}

/// "Read it to me": a story or book from her library read aloud with her voice, from where he left off.
public enum ReadAloudPlan {
    /// One piece read at a time (a paragraph, or part of a long one), with the reader block it belongs to.
    public struct Unit: Equatable, Sendable {
        public let text: String
        public let block: Int
        /// Where this piece sits in its paragraph, in characters (for the highlight and tap-to-move).
        /// Empty for something read that isn't on the page (the choices at a choice point).
        public let range: Range<Int>

        public init(text: String, block: Int, range: Range<Int> = 0..<0) {
            self.text = text
            self.block = block
            self.range = range
        }
    }

    /// Pieces longer than this are split at sentence ends (skip and pause work per piece).
    public static let maxUnitCharacters = 600
    /// How much audio is made ahead while reading, so a photo drawing in between doesn't stop it.
    public static let aheadSeconds: Double = 90
    /// Quiet after each paragraph of a guided story ("She walks me through it"), so he can follow along.
    public static let guidedPauseSeconds: Double = 2.5

    /// Seconds of quiet to add after `units[index]`: only for a guided story, only at a paragraph's end.
    public static func pauseAfter(_ index: Int, in units: [Unit], guided: Bool) -> Double {
        guard guided, units.indices.contains(index) else { return 0 }
        let next = index + 1
        guard units.indices.contains(next) else { return 0 }
        return units[next].block != units[index].block ? guidedPauseSeconds : 0
    }

    /// Kokoro's normal pace, for estimates: about 15 characters a second.
    public static let charactersPerSecond: Double = 15

    /// The pieces to read, starting at reader block `from` (the paragraph he last reached), and in
    /// that paragraph at character `offset` (a word he tapped).
    public static func units(_ blocks: [StoryLayout.Block], from start: Int = 0, offset: Int = 0) -> [Unit] {
        var units: [Unit] = []
        for (index, block) in blocks.enumerated() where index >= max(0, start) {
            guard case .paragraph(let text) = block else { continue }
            let chars = Array(text)
            for range in pieceRanges(chars, from: index == start ? offset : 0) {
                let spoken = HerVoice.spokenText(String(chars[range]))
                if !spoken.isEmpty { units.append(Unit(text: spoken, block: index, range: range)) }
            }
        }
        return units
    }

    /// A long paragraph in sentence-ended pieces of at most `limit` characters (a single sentence
    /// longer than that is cut at a space).
    public static func split(_ text: String, limit: Int = maxUnitCharacters) -> [String] {
        let chars = Array(text)
        return pieceRanges(chars, limit: limit).map { String(chars[$0]) }
    }

    /// `split`, as character ranges of the paragraph, starting at character `from`.
    public static func pieceRanges(_ chars: [Character], from: Int = 0, limit: Int = maxUnitCharacters) -> [Range<Int>] {
        guard let span = trimmed(chars, max(0, min(from, chars.count))..<chars.count) else { return [] }
        guard span.count > limit else { return [span] }
        var pieces: [Range<Int>] = []
        var pieceStart = span.lowerBound
        var i = span.lowerBound
        for sentence in sentenceRanges(chars, in: span) {
            if sentence.upperBound - pieceStart > limit, i > pieceStart {
                if let piece = trimmed(chars, pieceStart..<i) { pieces.append(piece) }
                pieceStart = i
            }
            // One sentence longer than the limit: cut at the last space inside it.
            while sentence.upperBound - pieceStart > limit {
                let window = pieceStart..<(pieceStart + limit)
                let cut = window.last { chars[$0] == " " && $0 > pieceStart } ?? window.upperBound
                if let piece = trimmed(chars, pieceStart..<cut) { pieces.append(piece) }
                pieceStart = cut
            }
            i = sentence.upperBound
        }
        if let piece = trimmed(chars, pieceStart..<span.upperBound) { pieces.append(piece) }
        return pieces
    }

    /// The sentences of `chars` inside `span`, each ending after its . ! ? or … (with no gaps).
    static func sentenceRanges(_ chars: [Character], in span: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = span.lowerBound
        var i = span.lowerBound
        while i < span.upperBound {
            guard ".!?…".contains(chars[i]) else { i += 1; continue }
            // Keep a run of marks ("?!", "...") and a closing quote or bracket with the sentence.
            var end = i + 1
            while end < span.upperBound, ".!?…\"'”’)".contains(chars[end]) { end += 1 }
            out.append(start..<end)
            start = end
            i = end
        }
        if start < span.upperBound { out.append(start..<span.upperBound) }
        return out
    }

    /// `range` without whitespace at either end, or nil when nothing is left.
    static func trimmed(_ chars: [Character], _ range: Range<Int>) -> Range<Int>? {
        var lo = range.lowerBound, hi = range.upperBound
        while lo < hi, chars[lo].isWhitespace { lo += 1 }
        while hi > lo, chars[hi - 1].isWhitespace { hi -= 1 }
        return lo < hi ? lo..<hi : nil
    }

    /// Seconds of audio a piece makes, roughly, at `speed`.
    public static func estimatedSeconds(_ text: String, speed: Float = 1) -> Double {
        Double(text.count) / charactersPerSecond / Double(max(0.5, speed))
    }

    /// Whether more audio should be made now: less than `aheadSeconds` is waiting to play.
    public static func shouldMakeMore(bufferedSeconds: Double) -> Bool {
        bufferedSeconds < aheadSeconds
    }

    public enum HeatAction: Equatable, Sendable {
        case go
        /// Keep playing what's made; make no more until it cools.
        case waitForCool
        case stop
    }

    public static func heatAction(_ heat: ModelUpdates.Heat) -> HeatAction {
        switch heat {
        case .nominal, .fair: .go
        case .serious: .waitForCool
        case .critical: .stop
        }
    }
}

import Foundation

/// Makes a prompt fit the model's context, measured with the model's real tokenizer.
///
/// `PromptBuilder` makes a first cut with estimates; this is the exact pass the engine runs on the
/// fully templated prompt, so prompt + reply can never exceed the context. Order of cuts:
/// 1. the oldest conversation turns (the last message is always kept),
/// 2. the running summary ("The story so far:"), halved until it fits or is gone,
/// 3. remembered facts, oldest first,
/// 4. as a last resort, the start of the last message.
public enum PromptFit {
    /// Tokens kept free for her reply in the chat.
    public static let replyTokens = 512
    /// Extra tokens kept free on top of the reply, for rounding in the template.
    public static let margin = 32
    /// Old turns are cut in steps of this many messages (four exchanges), never one at a time.
    public static let windowStep = 8

    /// How many whole steps cover `dropped` messages.
    static func windowSteps(_ dropped: Int) -> Int { (dropped + windowStep - 1) / windowStep }

    /// The most prompt tokens allowed for a reply of `replyTokens` in a context of `contextTokens`.
    public static func promptLimit(contextTokens: Int, replyTokens: Int = replyTokens) -> Int {
        contextTokens - replyTokens - margin
    }

    /// Returns the prompt trimmed until `count(prompt) <= limit`, or nil if even the smallest form
    /// doesn't fit. `count` must return the exact token count of the templated prompt.
    public static func fit(_ messages: [PromptMessage], limit: Int, count: ([PromptMessage]) -> Int) -> [PromptMessage]? {
        var prompt = messages
        guard limit > 0, !prompt.isEmpty else { return nil }
        if count(prompt) <= limit { return prompt }

        let hasSystem = prompt.first?.role == .system
        let firstTurn = hasSystem ? 1 : 0

        // 1. Oldest turns first, keeping the last message. Never start the turns on an assistant turn.
        // Found by binary search (a handful of counts, not one per turn), and cut in whole steps of
        // `windowStep` messages, so the start of the kept turns stays put for several turns and the
        // engine can keep reusing what it already read.
        let last = prompt.count - 1
        if last > firstTurn {
            let head = Array(prompt[..<firstTurn])
            func from(_ start: Int) -> [PromptMessage] { head + prompt[start...] }
            func valid(_ start: Int) -> Bool { start == last || prompt[start].role != .assistant }
            var lo = firstTurn + 1, hi = last
            if count(from(hi)) <= limit {
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if count(from(mid)) <= limit { hi = mid } else { lo = mid + 1 }
                }
                var start = min(last, firstTurn + windowSteps(lo - firstTurn) * windowStep)
                while !valid(start) { start += 1 }
                return from(start)
            }
            prompt = from(last)
        }

        guard hasSystem else { return shortenLast(prompt, limit: limit, count: count) }

        // 2. The summary, halved each time, then gone.
        while let shorter = shortenSummary(prompt[0].content) {
            prompt[0].content = shorter
            if count(prompt) <= limit { return prompt }
        }

        // 3. Remembered facts, oldest first.
        while let fewer = dropOldestFact(prompt[0].content) {
            prompt[0].content = fewer
            if count(prompt) <= limit { return prompt }
        }

        // 4. The start of the last message.
        return shortenLast(prompt, limit: limit, count: count)
    }

    static let summaryHeader = "The story so far:\n"
    static let factsHeader = "Things you remember:\n"

    /// Halves the summary block (keeping its newest half), or removes it when it's short. Nil if there is none.
    static func shortenSummary(_ system: String) -> String? {
        guard let header = system.range(of: summaryHeader) else { return nil }
        let start = header.lowerBound
        let bodyStart = header.upperBound
        let end = system[bodyStart...].range(of: "\n\n")?.lowerBound ?? system.endIndex
        let body = system[bodyStart..<end]
        var result = system
        if body.count < 200 {
            // Remove the whole block and the blank line before it.
            var removeStart = start
            if let blank = system[..<start].range(of: "\n\n", options: .backwards), blank.upperBound == start {
                removeStart = blank.lowerBound
            }
            result.removeSubrange(removeStart..<end)
        } else {
            let keep = body.suffix(body.count / 2)
            let trimmed = keep.drop { !$0.isWhitespace }.drop { $0.isWhitespace }
            result.replaceSubrange(bodyStart..<end, with: "…" + trimmed)
        }
        return result
    }

    /// Removes the first (oldest) fact line, or the whole block when it's the last one. Nil if there are none.
    static func dropOldestFact(_ system: String) -> String? {
        guard let header = system.range(of: factsHeader) else { return nil }
        let bodyStart = header.upperBound
        let end = system[bodyStart...].range(of: "\n\n")?.lowerBound ?? system.endIndex
        let lines = system[bodyStart..<end].split(separator: "\n", omittingEmptySubsequences: false)
        var result = system
        if lines.count <= 1 {
            var removeStart = header.lowerBound
            if let blank = system[..<removeStart].range(of: "\n\n", options: .backwards), blank.upperBound == removeStart {
                removeStart = blank.lowerBound
            }
            result.removeSubrange(removeStart..<end)
        } else {
            result.replaceSubrange(bodyStart..<end, with: lines.dropFirst().joined(separator: "\n"))
        }
        return result
    }

    /// Keeps the end of the last message, shortening until it fits. Nil when it can't.
    static func shortenLast(_ messages: [PromptMessage], limit: Int, count: ([PromptMessage]) -> Int) -> [PromptMessage]? {
        var prompt = messages
        guard let last = prompt.indices.last else { return nil }
        while prompt[last].content.count > 40 {
            let content = prompt[last].content
            prompt[last].content = "…" + content.suffix(content.count * 3 / 4)
            if count(prompt) <= limit { return prompt }
        }
        return count(prompt) <= limit ? prompt : nil
    }
}

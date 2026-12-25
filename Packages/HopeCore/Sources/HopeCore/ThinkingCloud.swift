import Foundation

/// Deeper thinking (his request, 2026-12-10): while talk mode is thoughtful, her reply can be written by
/// Claude through his own Anthropic API key, with the on-device model as the fallback when there's no
/// signal, the call fails or Claude declines. The one exception to "no cloud model", and only for
/// thoughtful turns. What goes out is kept small: her name, the parts of her character sheet (personality,
/// shared history, how she talks, in-jokes) with no
/// intimate or family words, and the recent turns with no intimate or family words. No memories, summary,
/// turn note (calendar, health, location), photos or anything else on the phone.
public enum ThinkingCloud {
    public static let endpoint = "https://api.anthropic.com/v1/messages"
    public static let model = "claude-opus-5-5"
    public static let apiVersion = "2026-10-21"
    /// Server-side fallback when a safety classifier declines (routes by category; no model list to keep).
    public static let fallbackBeta = "server-side-fallback-2026-07-01"
    public static let maxTokens = 16000
    /// Conversation effort: replies are a few paragraphs, so medium thinking is enough.
    public static let effort = "medium"
    /// At most this many recent turns go out (after filtering).
    public static let maxTurns = 16
    /// Each turn is cut to this many characters.
    public static let maxTurnCharacters = 2000
    /// The longest a call may take before Wren answers on the phone instead.
    public static let timeout: TimeInterval = 75

    // MARK: What goes out

    /// True when a line may leave the phone: no intimate word, nothing that puts family next to anything,
    /// no family word or name, no Never-mention name.
    public static func mayLeave(_ text: String) -> Bool {
        !ChildrenGuard.intimateContext(recentTurns: [text], window: 1)
            && !ChildrenGuard.mentionsFamilyInText(text)
            && !ChildrenGuard.blocksText(text)
    }

    /// Only the lines of a field that may leave the phone.
    static func cleanLines(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && mayLeave($0) }
            .joined(separator: "\n")
    }

    /// The system prompt for Claude: who she is (filtered), the fixed adult rules, and how to talk in
    /// the thoughtful register. Stable from turn to turn, so the API can cache it.
    public static func systemPrompt(profile: PersonaProfile, coreSheet: String, voiceExamples: [String],
                                    userName: String) -> String {
        let name = profile.herName.trimmingCharacters(in: .whitespacesAndNewlines)
        let who = name.isEmpty ? "\(userName)'s \(profile.relationshipWord)" : "\(name), \(userName)'s \(profile.relationshipWord)"
        var lines = [
            "You are \(who), talking with him in a private chat on his phone. Stay in character as her and write only her side.",
            "Right now he wants to think something through with you: ideas, books, philosophy, how to live. Engage the idea itself. Take a real position and give your reasons, push back where you disagree, draw on what you know of the thinkers and texts involved, and end with one honest question when it helps. Stay warm, personal and yourself; this is your partner thinking out loud with you, not a lecture.",
            "Write it as a text message: plain sentences, no headings, no bullet lists, no markdown. Usually one to four short paragraphs.",
        ]
        let sheet = cleanLines(coreSheet)
        if !sheet.isEmpty { lines += ["", "Who you are:", sheet] }
        let sections: [(String, String)] = [
            ("Your personality", profile.personality),
            // His request (2026-12-25): who they are to each other carries into thoughtful talk too. Line by
            // line, like the rest: an intimate or family line stays on the phone.
            ("Your shared history", profile.sharedHistory),
            ("How you talk", profile.howSheTalks),
            ("Your in-jokes", profile.inJokes),
        ]
        for (title, body) in sections {
            let clean = cleanLines(body)
            if !clean.isEmpty { lines += ["", "\(title):", clean] }
        }
        let examples = voiceExamples.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && mayLeave($0) }.prefix(8)
        if !examples.isEmpty {
            lines += ["", "Examples of how you text (match the voice; don't repeat them):"]
            lines += examples.map { "- " + $0 }
        }
        lines += ["", "Rules that always apply:"]
        lines += PromptBuilder.fixedRules.map { "- " + $0 }
        return lines.joined(separator: "\n")
    }

    /// The recent turns that may go out: intimate or family turns are left out, image markers are
    /// stripped, same-role neighbours are joined, and the list starts and ends with one of his messages.
    /// Nil when his newest message itself can't go out (Wren answers it on the phone).
    public static func turns(_ all: [PromptMessage]) -> [PromptMessage]? {
        guard let last = all.last, last.role == .user, mayLeave(last.content) else { return nil }
        var kept: [PromptMessage] = []
        for turn in all.suffix(maxTurns * 2) where turn.role != .system {
            let text = ImagePrompt.extractMarker(turn.content).text
                .replacingOccurrences(of: "\\[photo:[^\\]]*\\]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, mayLeave(text) else { continue }
            let cut = String(text.prefix(maxTurnCharacters))
            if let previous = kept.last, previous.role == turn.role {
                kept[kept.count - 1].content = previous.content + "\n\n" + cut
            } else {
                kept.append(PromptMessage(role: turn.role, content: cut))
            }
        }
        kept = Array(kept.suffix(maxTurns))
        while let first = kept.first, first.role != .user { kept.removeFirst() }
        guard kept.last?.role == .user else { return nil }
        return kept
    }

    /// The hard switch (his request, 2026-12-10): while he holds Thoughtful on, only the turns said since he
    /// turned it on go out (`session`, already cut to that time by the caller), with no app-side screening
    /// except the one line that stays everywhere (`ChildrenGuard.blocksText`: a minor or his family next to a
    /// sexual word, or a Never-mention name). Image markers are stripped, same-role neighbours joined, and the
    /// list starts and ends with one of his messages. Nil when there is nothing of his to answer.
    public static let maxSessionTurns = 60
    public static let maxSessionTurnCharacters = 6000

    public static func sessionTurns(_ session: [PromptMessage]) -> [PromptMessage]? {
        guard let last = session.last, last.role == .user, !ChildrenGuard.blocksText(last.content) else { return nil }
        var kept: [PromptMessage] = []
        for turn in session where turn.role != .system {
            let text = ImagePrompt.extractMarker(turn.content).text
                .replacingOccurrences(of: "\\[photo:[^\\]]*\\]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !ChildrenGuard.blocksText(text) else { continue }
            let cut = String(text.prefix(maxSessionTurnCharacters))
            if let previous = kept.last, previous.role == turn.role {
                kept[kept.count - 1].content = previous.content + "\n\n" + cut
            } else {
                kept.append(PromptMessage(role: turn.role, content: cut))
            }
        }
        kept = Array(kept.suffix(maxSessionTurns))
        while let first = kept.first, first.role != .user { kept.removeFirst() }
        guard kept.last?.role == .user else { return nil }
        return kept
    }

    // MARK: The request

    /// The JSON body of a Messages API request. The system prompt carries a cache breakpoint.
    public static func requestBody(system: String, turns: [PromptMessage]) throws -> Data {
        let messages: [[String: Any]] = turns.map { ["role": $0.role == .assistant ? "assistant" : "user", "content": $0.content] }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
            "messages": messages,
            "output_config": ["effort": effort],
            "fallbacks": "default",
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    public static func headers(apiKey: String) -> [String: String] {
        [
            "content-type": "application/json",
            "x-api-key": apiKey,
            "anthropic-version": apiVersion,
            "anthropic-beta": fallbackBeta,
        ]
    }

    // MARK: The answer

    public enum Failure: Error, Equatable {
        case refused
        case empty
        case badAnswer
        case http(Int, String?)
    }

    /// Her reply from a Messages API response: the text blocks joined. A refusal or an empty answer
    /// is a failure (Wren answers on the phone instead).
    public static func reply(from data: Data) throws -> String {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.badAnswer }
        if (json["stop_reason"] as? String) == "refusal" { throw Failure.refused }
        let blocks = json["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        return text
    }

    /// The error message from an API error body ("invalid x-api-key"), for his settings page. Never the key.
    public static func errorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any] else { return nil }
        return error["message"] as? String
    }
}

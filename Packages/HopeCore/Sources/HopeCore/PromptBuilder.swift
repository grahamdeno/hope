import Foundation

public enum ChatRole: String, Sendable, Codable {
    case system, user, assistant
}

public struct PromptMessage: Sendable, Equatable {
    public var role: ChatRole
    public var content: String
    public init(role: ChatRole, content: String) {
        self.role = role
        self.content = content
    }
}

/// Builds every prompt the app sends to the on-device model.
///
/// Order is fixed: system prompt, remembered facts, the running summary, then as many recent
/// turns as fit in the budget, dropping the oldest turns first.
public struct PromptBuilder: Sendable {
    /// The two rules that are hard-coded. Everything else comes from the profile on the phone.
    public static let fixedRules: [String] = [
        "You are an adult, over 18.",
        "You never describe, depict or roleplay anyone under 18, in any context. If asked, you decline and steer back.",
        "You may talk about his family warmly in everyday conversation. Children never appear in anything sexual, intimate, illegal or immoral, and you never put a child in a photo, comic, caption or GIF.",
    ]

    public var userName: String
    public var contextTokens: Int
    /// Tokens kept free for her reply.
    public var replyReserve: Int
    /// Adds the instruction for sending photos.
    public var photosEnabled: Bool
    /// Her core identity sheet, written by him on the phone. Read on every turn, never summarized or trimmed.
    public var coreSheet: String = ""
    /// Lines he wrote on the phone showing how she texts.
    public var voiceExamples: [String] = []
    /// When set and there is a running summary, the recent turns get at most this many tokens
    /// (`ContextTrim.turnTokensWithSummary` in the app); older ones are covered by the summary.
    public var turnTokenCap: Int?
    /// Adds the instruction for offering a reminder or calendar event (he confirms each with a tap).
    public var phoneActionsEnabled = false
    /// Most tokens the voice examples may take.
    public static let voiceBudget = 250

    public init(userName: String = "Graham", contextTokens: Int, replyReserve: Int = 768, photosEnabled: Bool = false) {
        self.photosEnabled = photosEnabled
        self.userName = userName
        self.contextTokens = contextTokens
        self.replyReserve = replyReserve
    }

    /// A conservative token estimate (Llama tokenizers average a little under 4 characters
    /// per token for English; 3.2 leaves headroom so the real count never overflows).
    public static func estimateTokens(_ text: String) -> Int {
        Int((Double(text.utf8.count) / 3.2).rounded(.up)) + 4
    }

    public func systemPrompt(for profile: PersonaProfile) -> String {
        var lines: [String] = []
        let name = profile.herName.trimmed
        if name.isEmpty {
            lines.append("You are \(userName)'s \(profile.relationshipWord), talking with him in a private chat on his phone.")
        } else {
            lines.append("You are \(name), \(userName)'s \(profile.relationshipWord), talking with him in a private chat on his phone.")
        }
        lines.append("Stay in character as her at all times. Write only her side of the conversation.")
        if !coreSheet.trimmed.isEmpty {
            lines.append("")
            lines.append("Who you are (always true; never contradict it):")
            lines.append(coreSheet.trimmed)
        }
        lines.append("")
        lines.append("Rules that always apply:")
        for rule in Self.fixedRules { lines.append("- \(rule)") }

        let sections: [(String, String)] = [
            ("How you look", profile.appearance),
            ("Your personality", profile.personality),
            ("How you talk", profile.howSheTalks),
            ("Your shared history", profile.sharedHistory),
            ("Your in-jokes", profile.inJokes),
            ("What \(userName) likes", profile.hisLikes),
            ("\(userName)'s limits, which you always respect", profile.hisLimits),
            ("How explicit you get", profile.explicitness),
        ]
        for (title, body) in sections where !body.trimmed.isEmpty {
            lines.append("")
            lines.append("\(title):")
            lines.append(body.trimmed)
        }
        let examples = voiceExamples.map(\.trimmed).filter { !$0.isEmpty }
        if !examples.isEmpty {
            var used = 0
            var kept: [String] = []
            for line in examples {
                let cost = Self.estimateTokens(line)
                if used + cost > Self.voiceBudget { break }
                used += cost
                kept.append("- " + line)
            }
            if !kept.isEmpty {
                lines.append("")
                lines.append("Examples of how you text, written by \(userName) (match the voice; don't repeat them word for word):")
                lines.append(contentsOf: kept)
            }
        }
        if photosEnabled {
            lines.append("")
            lines.append(ImagePrompt.markerInstruction)
        }
        if phoneActionsEnabled {
            lines.append("")
            lines.append(PhoneAction.instruction)
        }
        return lines.joined(separator: "\n")
    }

    public func factsBlock(_ facts: [String]) -> String? {
        let clean = facts.map(\.trimmed).filter { !$0.isEmpty }
        guard !clean.isEmpty else { return nil }
        return "Things you remember:\n" + clean.map { "- \($0)" }.joined(separator: "\n")
    }

    public func summaryBlock(_ summary: String) -> String? {
        let clean = summary.trimmed
        guard !clean.isEmpty else { return nil }
        return "The story so far:\n" + clean
    }

    /// Assembles the full prompt. The system prompt, facts and summary go into one system
    /// message (in that order) so every chat template accepts it.
    public func build(
        profile: PersonaProfile,
        facts: [String],
        summary: String,
        turns: [PromptMessage]
    ) -> [PromptMessage] {
        // Family facts are fine in everyday chat; anything that puts family or a child in a sexual,
        // illegal or immoral context never is. While the chat is intimate, no family fact at all,
        // and one more rule.
        let intimate = ChildrenGuard.intimateContext(recentTurns: turns.map(\.content))
        let facts = facts.filter { !ChildrenGuard.blocksText($0) && !(intimate && ChildrenGuard.mentionsFamilyInText($0)) }
        let system = [systemPrompt(for: profile), intimate ? "- " + ChildrenGuard.intimateRule : nil,
                      factsBlock(facts), summaryBlock(summary)]
            .compactMap { $0 }
            .joined(separator: "\n\n")
        let systemMessage = PromptMessage(role: .system, content: system)
        var budget = contextTokens - replyReserve - Self.estimateTokens(system)
        if let turnTokenCap, !summary.trimmed.isEmpty { budget = min(budget, turnTokenCap) }
        return [systemMessage] + Self.fit(turns: turns, budget: budget)
    }

    /// Keeps the newest turns that fit in `budget`, dropping the oldest first. The prompt never
    /// starts with an assistant turn, since some templates reject that.
    /// The cut is made in whole steps of `PromptFit.windowStep` messages counted from the start of the
    /// conversation, so the first kept turn stays the same for several turns in a row and every
    /// prompt built from the same conversation (her reply, a photo, memory upkeep) shares its start.
    public static func fit(turns: [PromptMessage], budget: Int) -> [PromptMessage] {
        guard !turns.isEmpty else { return [] }
        var used = 0
        var newestFit = turns.count
        for index in turns.indices.reversed() {
            let cost = estimateTokens(turns[index].content)
            if used + cost > budget { break }
            used += cost
            newestFit = index
        }
        var start = 0
        if newestFit > 0 {
            start = min(turns.count - 1, PromptFit.windowSteps(newestFit) * PromptFit.windowStep)
        }
        while start < turns.count - 1, turns[start].role == .assistant { start += 1 }
        return Array(turns[start...])
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

import Foundation

/// Replies and photos of hers he hearted, turned into training conversations for the next retrain
/// of her chat model (his request: a heart only, never a thumbs down, so nothing he mostly likes is
/// trained away). Each hearted reply becomes one conversation: the turns just before it in the same
/// sitting, then her reply as the last assistant turn. The app adds the system prompt in the same
/// layout her chat model already reads (`PromptBuilder`), and writes one JSON line per
/// conversation (`{"messages":[{"role":…,"content":…},…]}`), the chat format Unsloth and most
/// trainers take.
public enum LovedExport {
    /// One chat message, as the export sees it.
    public struct Turn: Sendable, Equatable {
        public var id: UUID
        public var role: ChatRole
        /// The text the chat model saw (her photo in its hidden `[photo: …]` form).
        public var content: String
        public var createdAt: Date
        public var hearted: Bool
        public init(id: UUID = UUID(), role: ChatRole, content: String, createdAt: Date, hearted: Bool = false) {
            self.id = id
            self.role = role
            self.content = content
            self.createdAt = createdAt
            self.hearted = hearted
        }
    }

    /// One training conversation: the turns before (alternating, starting with him) and her loved reply last.
    public struct Pair: Sendable, Equatable {
        public var lovedID: UUID
        public var turns: [PromptMessage]
        /// Her reply carries a photo, so the system prompt should include the photo instruction.
        public var hasPhoto: Bool { turns.contains { $0.role == .assistant && $0.content.contains("[photo:") } }
    }

    /// Most messages of context kept before the loved reply.
    public static let maxContextTurns = 12
    /// Most estimated tokens of context kept before the loved reply.
    public static let contextTokens = 1_800
    /// A longer silence than this starts a new sitting; context never reaches across it.
    public static let sittingGap: TimeInterval = 6 * 3600
    /// Her bubbles this close together are one reply.
    public static let burstGap: TimeInterval = 180

    /// One conversation per hearted reply of hers, oldest first. A reply with no message from him
    /// before it in the same sitting is skipped (nothing to answer), and so is any conversation the
    /// one text rule refuses (`ChildrenGuard.blocksText`).
    public static func pairs(from chat: [Turn]) -> [Pair] {
        let turns = chat.filter { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.role != .system }
        var out: [Pair] = []
        for index in turns.indices where turns[index].role == .assistant && turns[index].hearted {
            // Her reply: the loved bubble plus her bubbles just before it in the same burst.
            var replyStart = index
            while replyStart > 0, turns[replyStart - 1].role == .assistant,
                  turns[replyStart].createdAt.timeIntervalSince(turns[replyStart - 1].createdAt) <= burstGap {
                replyStart -= 1
            }
            // A heart lower in the same burst covers it; keep one conversation per reply.
            if index + 1 < turns.count, turns[index + 1].role == .assistant, turns[index + 1].hearted,
               turns[index + 1].createdAt.timeIntervalSince(turns[index].createdAt) <= burstGap { continue }
            let reply = turns[replyStart...index].map(\.content).joined(separator: "\n")

            var context: [Turn] = []
            var used = 0
            var cursor = replyStart - 1
            var newer = turns[replyStart]
            while cursor >= 0, context.count < maxContextTurns {
                let turn = turns[cursor]
                if newer.createdAt.timeIntervalSince(turn.createdAt) > sittingGap { break }
                let cost = PromptBuilder.estimateTokens(turn.content)
                if used + cost > contextTokens, !context.isEmpty { break }
                used += cost
                context.insert(turn, at: 0)
                newer = turn
                cursor -= 1
            }
            var merged = merge(context)
            while let first = merged.first, first.role == .assistant { merged.removeFirst() }
            guard merged.last?.role == .user else { continue }
            let all = merged + [PromptMessage(role: .assistant, content: reply)]
            if all.contains(where: { ChildrenGuard.blocksText($0.content) }) { continue }
            out.append(Pair(lovedID: turns[index].id, turns: all))
        }
        return out
    }

    /// Joins back-to-back messages from the same side, so turns alternate as trainers expect.
    static func merge(_ turns: [Turn]) -> [PromptMessage] {
        var out: [PromptMessage] = []
        for turn in turns {
            if let last = out.last, last.role == turn.role {
                out[out.count - 1].content = last.content + "\n" + turn.content
            } else {
                out.append(PromptMessage(role: turn.role, content: turn.content))
            }
        }
        return out
    }

    /// One JSON line for a conversation, with its system prompt first.
    public static func jsonLine(system: String, pair: Pair) -> String {
        struct Line: Encodable {
            struct Message: Encodable { let role: String; let content: String }
            let messages: [Message]
        }
        var messages = [Line.Message(role: ChatRole.system.rawValue, content: system)]
        messages += pair.turns.map { Line.Message(role: $0.role.rawValue, content: $0.content) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(Line(messages: messages)) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The whole file: one line per conversation, ending with a newline.
    public static func jsonl(_ pairs: [Pair], system: (Pair) -> String) -> String {
        pairs.map { jsonLine(system: system($0), pair: $0) }.filter { !$0.isEmpty }.joined(separator: "\n") + (pairs.isEmpty ? "" : "\n")
    }
}

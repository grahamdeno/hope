import Foundation

/// His mood emoji: when his whole message is one emoji from his set, a hidden line in her turn note tells her
/// what it means, so she answers in kind. An emoji inside ordinary text stays ordinary. The set is his to edit
/// (her Info tab); it lives on the phone only.
public enum MoodEmoji {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var emoji: String
        public var meaning: String
        public init(id: UUID = UUID(), emoji: String, meaning: String) {
            self.id = id
            self.emoji = emoji
            self.meaning = meaning
        }
    }

    public static let starters: [Entry] = [
        Entry(emoji: "😩", meaning: "rough day, comfort me"),
        Entry(emoji: "🔥", meaning: "I want you, flirt back"),
        Entry(emoji: "😴", meaning: "tired, keep it soft and short"),
        Entry(emoji: "🥰", meaning: "missing you, show affection"),
        Entry(emoji: "😤", meaning: "frustrated, let me vent, don't try to fix it"),
        Entry(emoji: "🎉", meaning: "good news, celebrate with me"),
        Entry(emoji: "🤔", meaning: "bored, entertain me"),
        Entry(emoji: "🏒", meaning: "the Caps game is on, talk hockey"),
    ]

    /// Longest meaning kept.
    public static let maxMeaning = 120

    /// The message with whitespace and emoji variation selectors removed, when it is a single emoji.
    public static func loneEmoji(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 1, let character = trimmed.first, isEmoji(character) else { return nil }
        return normalized(trimmed)
    }

    static func isEmoji(_ character: Character) -> Bool {
        character.unicodeScalars.contains { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0xFF) }
    }

    /// Drops variation selectors (U+FE0E, U+FE0F) so "❤️" and "❤" match.
    public static func normalized(_ emoji: String) -> String {
        String(String.UnicodeScalarView(emoji.unicodeScalars.filter { $0.value != 0xFE0F && $0.value != 0xFE0E }))
    }

    /// The entries that really work as a shortcut (one emoji and a meaning), in his order, for the quick
    /// picker in the chat's + panel. Sending one of these on its own is exactly what `noteLine` matches.
    public static func shortcuts(_ entries: [Entry]) -> [Entry] {
        var seen = Set<String>()
        return entries.filter { entry in
            guard let emoji = loneEmoji(entry.emoji),
                  !entry.meaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(emoji).inserted else { return false }
            return true
        }
    }

    /// The hidden line for her note, or nil when the message isn't a lone emoji from his set.
    public static func noteLine(for message: String, in entries: [Entry]) -> String? {
        guard let emoji = loneEmoji(message) else { return nil }
        guard let entry = entries.first(where: { normalized($0.emoji.trimmingCharacters(in: .whitespaces)) == emoji }) else { return nil }
        let meaning = String(entry.meaning.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxMeaning))
        guard !meaning.isEmpty else { return nil }
        return "His message is only \(entry.emoji), his mood signal for: \(meaning). Answer that mood in kind, naturally, without naming the emoji's meaning back to him."
    }
}

import Foundation

/// Choice points: at a few key beats she stops and offers him two or three short options, and the
/// next part goes on from the one he taps. Written by the same chat model, one part at a time, so no
/// other model runs and nothing extra heats the phone. No sample options live here.
public struct StoryRun: Codable, Equatable, Sendable {
    /// The steered request, as saved on the story.
    public var request: String
    /// His category brief, if any.
    public var brief: String
    public var plan: [Int]
    public var guided: Bool
    /// The next part to write (1-based).
    public var nextPart: Int
    /// Parts that end with options.
    public var choiceParts: [Int]
    /// Options waiting for his tap. Empty while writing or once finished.
    public var pending: [String]
    /// What he picked, for the next part's instruction.
    public var picked: String?
    /// He asked her to take the next part slower (the pace buttons while she read).
    public var slower: Bool

    public init(request: String, brief: String = "", plan: [Int], guided: Bool, nextPart: Int = 1,
                choiceParts: [Int] = [], pending: [String] = [], picked: String? = nil, slower: Bool = false) {
        self.request = request
        self.brief = brief
        self.plan = plan
        self.guided = guided
        self.nextPart = nextPart
        self.choiceParts = choiceParts
        self.pending = pending
        self.picked = picked
        self.slower = slower
    }

    public var isWaiting: Bool { !pending.isEmpty }

    /// Ready to write on from his pick. Nil when the pick isn't one of the options.
    public func choosing(_ option: String, slower: Bool = false) -> StoryRun? {
        guard pending.contains(option) else { return nil }
        var next = self
        next.picked = option
        next.pending = []
        next.slower = slower
        return next
    }
}

extension EroticLiterature {
    /// The marker each option line starts with in her reply.
    public static let choiceMarker = "CHOICE:"
    public static let maxChoices = 3
    public static let choiceWordCap = 12

    /// Which parts end with options: one for a short story, up to three for a long one, never the last part.
    public static func choiceParts(partCount: Int) -> [Int] {
        switch partCount {
        case ..<2: return []
        case 2: return [1]
        case 3...4: return [partCount / 2]
        case 5...7: return [max(1, partCount / 3), max(2, partCount * 2 / 3)]
        default: return [partCount / 4, partCount / 2, partCount * 3 / 4]
        }
    }

    /// Added to a part that ends with options.
    public static func choiceInstruction(guided: Bool) -> String {
        let who = guided ? "she offers him" : "he gets to choose between"
        return """
        End this part at a moment where the story could go more than one way. After the last paragraph, add two or three short options \(who) for what happens next, each on its own line starting with \(choiceMarker) and under ten words. Nothing after the options.
        """
    }

    /// Added to the part after his pick.
    public static func pickedInstruction(_ picked: String, slower: Bool) -> String {
        var line = "He chose: \(clip(picked, words: choiceWordCap)). Continue straight on from that choice, as if it had always been the plan."
        if slower { line += " He asked for it slower: linger, and give each moment more time." }
        return line
    }

    /// Puts extra lines in before "Prose already written", or at the end.
    public static func withExtra(_ instruction: String, extra: [String]) -> String {
        let lines = extra.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return instruction }
        let block = lines.joined(separator: "\n")
        if let range = instruction.range(of: "\n\nProse already written") {
            return String(instruction[..<range.lowerBound]) + "\n" + block + String(instruction[range.lowerBound...])
        }
        return instruction + "\n" + block
    }

    /// The prose without the option lines, and the options (two or three, cleaned). Anything after
    /// the first option line is not prose.
    public static func splitChoices(_ text: String) -> (prose: String, choices: [String]) {
        var prose: [String] = []
        var choices: [String] = []
        var inChoices = false
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            let cleaned = String(line.drop { "-*•0123456789.) \t".contains($0) })
            if cleaned.uppercased().hasPrefix(choiceMarker) {
                inChoices = true
                let option = cleanChoice(String(cleaned.dropFirst(choiceMarker.count)))
                if !option.isEmpty, !choices.contains(option), choices.count < maxChoices { choices.append(option) }
                continue
            }
            if !inChoices { prose.append(line) }
        }
        return (prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), choices)
    }

    static func cleanChoice(_ text: String) -> String {
        let words = clip(text, words: choiceWordCap)
        return words.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”*#[]() ").union(.whitespaces))
    }

    /// The paragraph kept in the story where he chose, so a reread (and Read to me) shows the path.
    public static func choiceMarkLine(_ picked: String) -> String { "(You chose: \(picked).)" }

    /// What Read to me says at a choice point; then it waits for his tap.
    public static func spokenChoices(_ options: [String]) -> String {
        guard !options.isEmpty else { return "" }
        let named = options.enumerated().map { "\($0.offset + 1): \($0.element)." }.joined(separator: " ")
        return "What happens next? \(named) Tap your choice."
    }
}

/// Live pacing while she reads: Slower, Hold, Keep going.
public enum ReadingPace: String, Codable, Sendable {
    case normal, slower

    /// Her voice speed for this pace, from his usual speed.
    public func speed(_ usual: Float) -> Float { self == .slower ? max(0.5, usual * 0.85) : usual }
    /// Playback rate for the audio already made (live or made ahead on the charger), applied the
    /// moment he taps, with the pitch kept.
    public var playbackRate: Float { self == .slower ? 0.85 : 1 }
    /// Extra quiet after each paragraph.
    public var paragraphPause: Double { self == .slower ? 1.5 : 0 }
}

/// A story saved with "Write tonight": written in Night mode on the charger, ready in the morning.
public struct TonightStory: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// The steered request, as it will be saved on the story.
    public var request: String
    public var brief: String
    public var minutes: Int?
    public var choices: Bool
    /// The category it came from, if any (to remember it for "Again, but…").
    public var recipe: StoryRecipe?
    public var savedAt: Date
    /// Nights it failed; dropped after `maxTries`.
    public var tries: Int

    public static let maxTries = 2

    public init(id: UUID = UUID(), request: String, brief: String = "", minutes: Int? = nil, choices: Bool = false,
                recipe: StoryRecipe? = nil, savedAt: Date = Date(), tries: Int = 0) {
        self.id = id
        self.request = request
        self.brief = brief
        self.minutes = minutes
        self.choices = choices
        self.recipe = recipe
        self.savedAt = savedAt
        self.tries = tries
    }
}

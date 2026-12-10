import Foundation

/// Talk mode (his request, 2026-12-10): her chat moves between a passionate register and a thoughtful one
/// (serious ideas, philosophy) and back, without a second model. Each message he sends gets one yes/no vote
/// ("is this a serious, thinking conversation?") from word cues plus Apple's on-device sentence embedding
/// (the same vectors the chat already stores for recall, so the vote costs no model load and no heat).
/// The register changes only after two votes in a row agree, except that an intimate message brings
/// her back at once. The register shapes only the hidden turn note, the temperature and the reply length,
/// so the start of the prompt (and the model's cache) stays the same.
public enum TalkMode {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        case passionate, thoughtful
    }

    /// His choice in the + panel. Auto lets the votes decide; the other two hold that register.
    public enum Choice: String, Codable, Sendable, CaseIterable {
        case auto, passionate, thoughtful

        public var title: String {
            switch self {
            case .auto: "Auto"
            case .passionate: "Passionate"
            case .thoughtful: "Thoughtful"
            }
        }
    }

    /// One message's vote. `mode` nil means it says nothing either way ("yes", "haha", an emoji).
    public struct Vote: Equatable, Sendable {
        public var mode: Mode?
        /// A strong vote changes the register at once instead of after two in a row.
        public var strong: Bool
        public init(mode: Mode?, strong: Bool = false) {
            self.mode = mode
            self.strong = strong
        }
        public static let unsure = Vote(mode: nil)
    }

    // MARK: The vote

    /// Words and phrases that mark a thinking conversation. A trailing `*` matches any ending
    /// ("philosoph*" = philosophy, philosophical). Matched as whole words.
    static let thinkingCues: [String] = [
        "philosoph*", "metaphysic*", "epistemolog*", "ontolog*", "existential*", "existentialism", "nihilis*",
        "absurdism", "stoic*", "stoicism", "ethic*", "moral*", "virtue*", "justice", "free will", "determinism",
        "conscious*", "the self", "identity", "meaning of", "meaningful", "meaningless", "purpose", "truth",
        "reality", "mortality", "death", "dying", "afterlife", "soul", "religion", "religious",
        "faith", "suffering", "happiness", "the good life", "human nature", "society", "civilization",
        "nietzsche", "kant", "plato", "aristotle", "socrates", "socratic", "descartes", "hume", "spinoza",
        "camus", "sartre", "kierkegaard", "schopenhauer", "heidegger", "wittgenstein", "marcus aurelius",
        "seneca", "epictetus", "dostoevsky", "tolstoy", "jung", "freud", "zarathustra", "ubermensch",
        "will to power", "eternal recurrence", "amor fati", "categorical imperative", "utilitarian*",
        "argument", "paradox", "dilemma", "thought experiment", "hypothesis", "theory", "principle*",
        "do you believe", "what do you think about", "what do you make of", "do you think that",
        "why do we", "why do people", "is it wrong", "is it right", "what makes", "what does it mean",
        "how should we", "how should i live", "what is the point", "devil s advocate", "convince me",
        "disagree", "counterpoint", "in a sense", "fundamentally", "objectively", "subjective*",
    ]

    /// Normalized words: lowercase letters and digits, single spaces, padded so " cue " matches whole words.
    static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let words = folded.replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .split(separator: " ")
        return " " + words.joined(separator: " ") + " "
    }

    /// How many distinct thinking cues the message has.
    public static func cueCount(_ text: String) -> Int {
        let haystack = normalized(text)
        return thinkingCues.reduce(0) { count, cue in
            if cue.hasSuffix("*") {
                let stem = " " + cue.dropLast()
                return haystack.contains(stem) ? count + 1 : count
            }
            return haystack.contains(" \(cue) ") ? count + 1 : count
        }
    }

    public static func wordCount(_ text: String) -> Int {
        normalized(text).split(separator: " ").count
    }

    /// The embedding has to lean this far toward the thinking examples (cosine, thinking minus close)
    /// to count on its own, or this far the other way to vote passionate.
    public static let leanThoughtful: Float = 0.06
    public static let leanPassionate: Float = -0.04

    /// The yes/no vote for one message.
    /// - intimate: the message has a word from the intimate list (`ChildrenGuard.intimateContext` on it alone).
    /// - lean: cosine to the thinking examples minus cosine to the close examples; nil without an embedding.
    public static func vote(_ text: String, intimate: Bool, lean: Float?) -> Vote {
        if intimate { return Vote(mode: .passionate, strong: true) }
        let words = wordCount(text)
        let cues = cueCount(text)
        let asks = text.contains("?")
        if cues >= 3 || (cues >= 2 && words >= 10) { return Vote(mode: .thoughtful, strong: words >= 25) }
        if cues >= 2 { return Vote(mode: .thoughtful) }
        if let lean {
            if cues == 1, lean > 0 { return Vote(mode: .thoughtful) }
            if words >= 8, lean >= leanThoughtful + (asks ? -0.02 : 0) { return Vote(mode: .thoughtful) }
            if words >= 4, cues == 0, lean <= leanPassionate { return Vote(mode: .passionate) }
        } else if cues == 1, asks, words >= 8 {
            return Vote(mode: .thoughtful)
        }
        // Short answers ("yes", "mm", "go on") follow the conversation; they don't vote.
        return .unsure
    }

    // MARK: The switch

    /// The register and the votes leading toward a change. Kept in UserDefaults on the phone.
    public struct State: Codable, Equatable, Sendable {
        public var mode: Mode = .passionate
        /// Votes in a row for the other register.
        public var leaning = 0
        /// Her replies written since the last change (blend over the first few).
        public var repliesSinceChange = 99

        public init(mode: Mode = .passionate) {
            self.mode = mode
        }

        /// Counts one vote. Returns true when the register changed. Two agreeing votes in a row change it;
        /// a strong vote changes it at once. A vote for the current register clears the lean; an unsure
        /// message leaves it as it is (a "yes" in the middle of an argument doesn't break the run).
        @discardableResult
        public mutating func apply(_ vote: Vote) -> Bool {
            guard let wanted = vote.mode else { return false }
            if wanted == mode {
                leaning = 0
                return false
            }
            leaning += 1
            guard vote.strong || leaning >= TalkMode.votesToChange else { return false }
            mode = wanted
            leaning = 0
            repliesSinceChange = 0
            return true
        }

        /// One of her replies was written.
        public mutating func replied() {
            repliesSinceChange = min(99, repliesSinceChange + 1)
        }
    }

    public static let votesToChange = 2

    /// How far into the current register her reply is: 0.5 for the first reply after a change, 0.8 for
    /// the second, then fully in it. Held registers (his choice) are always 1.
    public static func blend(repliesSinceChange: Int) -> Double {
        switch repliesSinceChange {
        case ..<1: 0.5
        case 1: 0.8
        default: 1
        }
    }

    /// The register her next reply uses.
    public static func effective(choice: Choice, state: State) -> Mode {
        switch choice {
        case .auto: state.mode
        case .passionate: .passionate
        case .thoughtful: .thoughtful
        }
    }

    // MARK: What the register changes

    /// Thoughtful replies run cooler than his Creativity setting (never warmer), with a floor.
    public static func thoughtfulTemperature(base: Double) -> Double {
        min(base, max(0.45, base - 0.2))
    }

    /// The temperature for her next reply. `blend` moves from the old register's value to the new one's.
    public static func temperature(base: Double, mode: Mode, blend: Double) -> Double {
        let target = mode == .thoughtful ? thoughtfulTemperature(base: base) : base
        let from = mode == .thoughtful ? base : thoughtfulTemperature(base: base)
        let value = from + (target - from) * min(1, max(0, blend))
        return (value * 100).rounded() / 100
    }

    /// Thoughtful replies may run longer.
    public static let thoughtfulReplyTokens = 768

    public static func replyTokens(mode: Mode, blend: Double, normal: Int = PromptFit.replyTokens) -> Int {
        guard mode == .thoughtful else { return normal }
        return normal + Int(Double(thoughtfulReplyTokens - normal) * min(1, max(0, blend)))
    }

    /// The line added to the hidden turn note. Nil when she's simply in her usual passionate register.
    public static func noteLine(mode: Mode, blend: Double) -> String? {
        switch (mode, blend >= 1) {
        case (.thoughtful, true):
            return "Talk: he wants to think this through with you. Engage the idea itself: take a real position, give your reasons, push back where you disagree, and end with one honest question. Longer, careful sentences are fine. Stay warm and yourself; keep flirting light unless he turns it back."
        case (.thoughtful, false):
            return "Talk: the conversation is turning serious. Follow him into the idea and answer it properly, letting the heat settle naturally rather than dropping it."
        case (.passionate, false):
            return "Talk: he's coming back to you from the serious talk. Let the warmth and desire return naturally; you can carry a thread of what you were discussing."
        case (.passionate, true):
            return nil
        }
    }
}

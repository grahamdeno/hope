import Foundation

/// Decides whether his message asks her for a photo. The keyword rules (`PhotoIntent`) are the fast
/// path; anything they don't settle is asked of the chat model already in memory as a one-word yes/no
/// question, scored from its next-token logits (no text is generated). Neutral wording only.
public enum PhotoRequestClassifier {
    public enum FastPath: Equatable, Sendable {
        /// The keywords already say it's a request.
        case yes
        /// He said not to, or there's nothing to ask about.
        case no
        /// Ask the model.
        case ask
    }

    /// At or above this probability of "yes" it counts as a request. Leans to no: a photo he didn't
    /// ask for interrupts the chat for a minute; a missed one he can ask again for in plainer words.
    public static let threshold = 0.6
    /// The model sees at most this much of his message and of her last one.
    public static let maxCharacters = 400

    public static func fastPath(_ text: String) -> FastPath {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if PhotoIntent.isNegated(trimmed) { return .no }
        if PhotoIntent.isRequest(trimmed) { return .yes }
        // Nothing with letters in it ("👍", "?", "...") can be a request on its own.
        if !trimmed.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) { return .no }
        return .ask
    }

    static func clip(_ text: String) -> String {
        let clean = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count > maxCharacters ? String(clean.suffix(maxCharacters)) : clean
    }

    /// The yes/no question. Her previous message is context ("want to see?" then "yes please").
    public static func prompt(message: String, herPrevious: String?) -> [PromptMessage] {
        var question = ""
        if let herPrevious, !herPrevious.isEmpty {
            question += "Her previous message: \"\(clip(herPrevious))\"\n"
        }
        question += "His message: \"\(clip(message))\"\n\n"
        question += "Is he asking her to send him a photo or picture of herself, or to show herself to him on camera (a selfie, what she is wearing, what she looks like right now)? Answer with one word: yes or no."
        return [
            PromptMessage(role: .system, content: "You classify one chat message. You answer with a single word, yes or no, and nothing else."),
            PromptMessage(role: .user, content: question),
        ]
    }

    /// The spellings the first answer token can take.
    public static let yesWords = ["yes", "Yes", " yes", " Yes", "YES"]
    public static let noWords = ["no", "No", " no", " No", "NO"]

    /// Probability of "yes" from the logits of the yes and no spellings (log-sum-exp per side, then a
    /// two-way softmax). Nil when either side has no usable logits.
    public static func probability(yesLogits: [Float], noLogits: [Float]) -> Double? {
        func lse(_ values: [Float]) -> Double? {
            let finite = values.map(Double.init).filter(\.isFinite)
            guard let top = finite.max() else { return nil }
            return top + log(finite.reduce(0) { $0 + exp($1 - top) })
        }
        guard let yes = lse(yesLogits), let no = lse(noLogits) else { return nil }
        return 1 / (1 + exp(no - yes))
    }

    /// The final call: the fast path when it settles it, else the model's probability (no answer from
    /// the model counts as no).
    public static func decide(_ fast: FastPath, probability: Double?) -> Bool {
        switch fast {
        case .yes: true
        case .no: false
        case .ask: (probability ?? 0) >= threshold
        }
    }
}

/// "Show, don't describe": her reply describes her own pose or position right now ("*leans back
/// against the counter*", "I'm curled up on the couch"). Keywords first; anything they don't settle is
/// the same yes/no question to the chat model. Neutral wording only.
public enum PoseIntent {
    static let poseWords = "lying|laying|lie back|lies back|leaning|leans|lean back|sitting|sits|sat down|kneeling|kneels|on my knees|curled up|curls up|stretched out|stretches out|stretching|standing|stands|bending|bends|arching|arches|straddling|reclining|reclines|sprawled|perched|perches|crouching|crouches|propped|posing|poses|twirls|spins around|turns around|lounging|lounges"
    static let selfWords = "i'm|i am|im|i|me|my|myself"

    public enum FastPath: Equatable, Sendable { case yes, no, ask }

    /// At or above this the pose is shown.
    public static let threshold = 0.65

    public static func fastPath(_ reply: String) -> FastPath {
        let lower = " " + reply.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        let pose = has("\\b(\(poseWords))\\b")
        guard pose else { return .no }
        // An action in asterisks with a pose word: "*leans against the doorframe*".
        if has("\\*[^*]{0,80}\\b(\(poseWords))\\b[^*]{0,80}\\*") { return .yes }
        // First person and a pose word close together: "I'm lying on the bed".
        if has("\\b(\(selfWords))\\b\\s+(\\w+\\s+){0,2}(\(poseWords))\\b") { return .yes }
        // A pose word about someone else, or a question ("are you sitting?"): ask the model.
        return .ask
    }

    public static func prompt(reply: String) -> [PromptMessage] {
        let clean = PhotoRequestClassifier.clip(reply)
        return [
            PromptMessage(role: .system, content: "You classify one chat message. You answer with a single word, yes or no, and nothing else."),
            PromptMessage(role: .user, content: "Her message: \"\(clean)\"\n\nDoes she describe her own body position or pose right now (how she is sitting, lying, standing, leaning or moving)? Answer with one word: yes or no."),
        ]
    }

    public static func decide(_ fast: FastPath, probability: Double?) -> Bool {
        switch fast {
        case .yes: true
        case .no: false
        case .ask: (probability ?? 0) >= threshold
        }
    }

    /// Not every turn: at most one pose photo every `minimumMessages` of her messages, and never right
    /// after a photo of hers.
    public static let minimumMessages = 4
    public static func allowed(herRecentHadPhoto: [Bool]) -> Bool {
        !herRecentHadPhoto.suffix(minimumMessages).contains(true)
    }
}

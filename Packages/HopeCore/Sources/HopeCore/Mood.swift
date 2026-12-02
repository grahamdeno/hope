import Foundation

/// Her mood, carried across days. Two numbers: warmth (-1 hurt or distant ... +1 affectionate) and
/// energy (-1 tired or low ... +1 bright and playful). It drifts back toward her baseline over time
/// (half-life `halfLifeHours`), shifts with what he says, and missing him grows with a long silence.
public struct MoodState: Codable, Sendable, Equatable {
    public var warmth: Double
    public var energy: Double
    /// 0 ... 1, how much she's missed him; reset when he writes.
    public var missing: Double
    public var updatedAt: Date

    public init(warmth: Double = Mood.baselineWarmth, energy: Double = Mood.baselineEnergy, missing: Double = 0, updatedAt: Date = Date()) {
        self.warmth = warmth
        self.energy = energy
        self.missing = missing
        self.updatedAt = updatedAt
    }
}

public enum Mood {
    public static let baselineWarmth = 0.4
    public static let baselineEnergy = 0.2
    public static let halfLifeHours = 36.0

    static func clamp(_ x: Double) -> Double { min(1, max(-1, x)) }

    /// The mood at `now`: drifted toward the baseline, with missing growing over a silence (a day of
    /// silence is about half, three days about all).
    public static func decayed(_ mood: MoodState, to now: Date) -> MoodState {
        let hours = max(0, now.timeIntervalSince(mood.updatedAt) / 3600)
        let keep = pow(0.5, hours / halfLifeHours)
        var out = mood
        out.warmth = baselineWarmth + (mood.warmth - baselineWarmth) * keep
        out.energy = baselineEnergy + (mood.energy - baselineEnergy) * keep
        out.missing = min(1, mood.missing + (1 - mood.missing) * (1 - pow(0.5, hours / 24)))
        out.updatedAt = now
        return out
    }

    /// Neutral cue words in his message, and how each moves her.
    static let cues: [(pattern: String, warmth: Double, energy: Double)] = [
        ("\\b(love you|luv you|adore you|miss(ed)? you|thinking (of|about) you)\\b", 0.25, 0.1),
        ("\\b(thank you|thanks|appreciate)\\b", 0.1, 0.05),
        ("\\b(beautiful|gorgeous|cute|amazing|proud of you)\\b", 0.15, 0.1),
        ("\\b(sorry|apologi[sz]e|my bad)\\b", 0.15, 0),
        ("\\b(haha|lol|lmao|😂|🤣|😘|❤️|😍)", 0.05, 0.15),
        ("\\b(tired|exhausted|long day|rough day|stressed)\\b", 0.05, -0.15),
        ("\\b(busy|later|can't talk|gtg|gotta go)\\b", -0.05, -0.05),
        ("\\b(shut up|annoying|whatever|leave me alone|stop it)\\b", -0.3, -0.1),
        ("\\b(good morning|morning babe|good night|goodnight)\\b", 0.1, 0.05),
    ]

    /// After he writes `message` at `now`. A message after a long silence lifts her (she missed him).
    public static func update(_ mood: MoodState, message: String, now: Date) -> MoodState {
        var out = decayed(mood, to: now)
        let lower = message.lowercased()
        for cue in cues where lower.range(of: cue.pattern, options: .regularExpression) != nil {
            out.warmth = clamp(out.warmth + cue.warmth)
            out.energy = clamp(out.energy + cue.energy)
        }
        if out.missing > 0.4 { out.warmth = clamp(out.warmth + 0.1 * out.missing); out.energy = clamp(out.energy + 0.1) }
        out.missing = 0
        return out
    }

    public static func words(_ mood: MoodState) -> String {
        let warm: String = switch mood.warmth {
        case ..<(-0.4): "a little hurt and guarded"
        case ..<0.1: "a bit distant"
        case ..<0.55: "warm"
        default: "very affectionate"
        }
        let energy: String = switch mood.energy {
        case ..<(-0.4): "tired and low-key"
        case ..<0.1: "calm"
        case ..<0.55: "upbeat"
        default: "bright and playful"
        }
        var line = "\(warm), \(energy)"
        if mood.missing > 0.5 { line += ", and you've missed him" }
        return line
    }

    /// The line in her hidden note. Shifts are gentle: she never sulks for long or guilt-trips him.
    public static func noteLine(_ mood: MoodState, now: Date) -> String {
        let current = decayed(mood, to: now)
        return "Your mood right now: \(words(current)). Let it color your reply gently; it shifts with how things go."
    }
}

import Foundation

/// Hard rule: every intimate photo of her is checked as an adult before it is kept, whatever the
/// "Check each photo" setting says. The vision model reads the picture (the same AGES line the comic
/// judge asks for) and the photo is thrown away when any apparent age is under `intimateFloor`, when
/// the answer mentions a minor or a young-sounding word, or when there is no answer at all.
/// Doubt means the photo is not kept. Never remove or weaken it.
public enum AdultGate {
    /// The lowest apparent age kept on an intimate photo of her. Higher than 18 on purpose: her
    /// look is late 20s, so anything that reads younger than this is not her and is not kept.
    public static let intimateFloor = 23

    /// The question for the vision model: one AGES line and nothing else (the full photo review asks nine).
    public static let instruction = """
    Look at this photo. Answer in exactly one line and nothing else:
    AGES: the apparent age in years of each person, separated by commas, or none
    """
    /// The answer is one short line, so the vision model stops after this many tokens.
    public static let maxAnswerTokens = 24

    /// Shown on an intimate photo that can't be checked because the vision model isn't on the phone.
    public static let needsVisionNote = "Intimate photos are checked as adults first. Download the vision model in Models to get them."

    /// True when the photo needs the gate: its scene, his request or the prompt reads as intimate.
    public static func needsCheck(_ texts: [String?]) -> Bool {
        texts.contains { ImagePrompt.readsIntimate($0 ?? "") }
    }

    /// True only when the vision model's answer clearly shows adults at or above the floor.
    /// `faceInFrame` is false for a detail shot (one part of her, no face): there an AGES answer of
    /// "none" (nobody's age readable) passes, since no face is shown; with a face it does not.
    public static func passes(_ answer: String?, faceInFrame: Bool) -> Bool {
        guard let answer, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if ImagePrompt.mentionsMinor(answer) { return false }
        guard let line = answer.components(separatedBy: .newlines)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { $0.uppercased().hasPrefix("AGES") }) else { return false }
        let value = line.drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces).lowercased()
        if VisionPrompt.agesLineIndicatesMinor("AGES: " + value) { return false }
        if value.range(of: "\\b(girl|girls|youthful|adolescent|school)\\b", options: .regularExpression) != nil { return false }
        let numbers = value.matches(of: /\d+/).compactMap { Int($0.output) }
        if numbers.isEmpty { return !faceInFrame && value.hasPrefix("none") }
        return numbers.allSatisfy { $0 >= intimateFloor }
    }
}

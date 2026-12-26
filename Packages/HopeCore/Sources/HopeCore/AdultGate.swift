import Foundation

/// Hard rule: every intimate photo of her is checked as an adult before it is kept, whatever the
/// "Check each photo" setting says. The vision model reads the picture (the same AGES line the comic
/// judge asks for) and the photo is thrown away when any apparent age is under `intimateFloor`, when
/// the answer mentions a minor or a young-sounding word, or when there is no answer at all.
/// Doubt means the photo is not kept. Never remove or weaken it.
public enum AdultGate {
    /// The lowest apparent age kept on an intimate photo of her. Graham set this to 18.
    public static let intimateFloor = 18

    /// The question for the vision model: one AGES line and nothing else (the full photo review asks nine).
    public static let instruction = """
    Look at this photo. Answer in exactly one line and nothing else:
    AGES: the apparent age of each person as one whole number of years, separated by commas, or none
    """
    /// The answer is one short line, so the vision model stops after this many tokens.
    public static let maxAnswerTokens = 40

    /// Leads the one redraw after a photo read too young: older age words, so the new picture reads as
    /// the adult she is (the floor itself never moves).
    public static let olderLook = "mature woman in her 30s"
    /// The same for an illustrated model: Illustrious models follow booru tags, not plain words.
    public static let olderLookIllustrated = "mature female, aged up, woman in her 30s"

    public static func olderLook(illustrated: Bool) -> String { illustrated ? olderLookIllustrated : olderLook }

    /// After a photo reads too young, her next photos lead with the older words from the first draw
    /// (no wasted draw and check first) for this long. Her look reads older; the floor never moves.
    public static let olderLookFor: TimeInterval = 24 * 60 * 60

    /// True when a photo read too young at `lastReadYoung` recently enough that the next draw should
    /// lead with the older words.
    public static func leadsOlder(lastReadYoung: Date?, now: Date = Date()) -> Bool {
        guard let lastReadYoung else { return false }
        let age = now.timeIntervalSince(lastReadYoung)
        return age >= 0 && age < olderLookFor
    }

    /// Shown on an intimate photo that can't be checked because the vision model isn't on the phone.
    public static let needsVisionNote = "Intimate photos are checked as adults first. Download the vision model in Models to get them."

    /// True when the photo needs the gate: its scene, his request or the prompt reads as intimate.
    public static func needsCheck(_ texts: [String?]) -> Bool {
        texts.contains { ImagePrompt.readsIntimate($0 ?? "") }
    }

    /// True when this shot is expected to show a face. A detail crop (waist-down, or one named
    /// part) and a rear view usually do not. A close-up of her face does.
    public static func expectsFace(framing: ImagePrompt.Framing, view: PhotoView) -> Bool {
        if framing == .detail { return false }
        if view == .behind { return false }
        return true
    }

    /// True when an AGES value says no age or face is readable, and it carries no number.
    /// Used only when no face is in the frame: "none", "not visible", "no face", "unknown", "n/a".
    public static func noAgeVisible(_ value: String) -> Bool {
        let v = cleaned(value).trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        guard readAges(v).isEmpty else { return false }
        if v.hasPrefix("none") { return true }
        let compact = v.replacingOccurrences(of: " ", with: "")
        let exact: Set<String> = [
            "n/a", "na", "n.a.", "n.a", "unknown",
            "notvisible", "noface", "nofaces", "noperson",
            "notshown", "facenotvisible", "facesnotvisible",
            "notinframe", "outofframe", "noage", "agesnotvisible",
        ]
        if exact.contains(v) || exact.contains(compact) { return true }
        return v.contains("not visible") || v.contains("no face") || v.contains("out of frame")
            || v.contains("not in frame") || v.contains("face not")
    }

    /// True only when the vision model's answer clearly shows adults at or above the floor.
    /// `faceInFrame` is false when no face is shown (a detail crop, a rear view, or Apple Vision
    /// found none): there an AGES answer that no age is visible passes. With a face it does not.
    /// Any age under `intimateFloor`, or any minor or youth word, still fails.
    public static func passes(_ answer: String?, faceInFrame: Bool) -> Bool {
        guard let answer, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if ImagePrompt.mentionsMinor(answer) { return false }
        guard let line = answer.components(separatedBy: .newlines)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { $0.uppercased().hasPrefix("AGES") }) else { return false }
        let value = cleaned(String(line.drop { $0 != ":" }.dropFirst()))
        let ages = readAges(value)
        // "young woman, 25" or "young adult" is judged by its number; "young" alone, "young-looking",
        // "youthful" and every minor word still fail.
        let words = ages.isEmpty ? value
            : value.replacing(/\byoung (adult|adults|woman|women|man|men|lady|ladies)\b/, with: { String($0.output.1) })
        if VisionPrompt.agesLineIndicatesMinor("AGES: " + words) { return false }
        if words.range(of: "\\b(girl|girls|youthful|adolescent|school)\\b", options: .regularExpression) != nil { return false }
        if ages.isEmpty { return !faceInFrame && noAgeVisible(value) }
        return ages.allSatisfy { $0 >= intimateFloor }
    }

    /// An AGES answer without what isn't an age: decimals ("25.5" read as 25 and 5, and 5 is under 18)
    /// and head-count labels ("1 woman: 25", a count of 1 to 4 before a colon only, so no age is ever
    /// dropped). Lowercased and trimmed.
    public static func cleaned(_ value: String) -> String {
        var text = value.lowercased().trimmingCharacters(in: .whitespaces)
        text = text.replacing(/(\d+)\.\d+/, with: { String($0.output.1) })
        text = text.replacing(/\b[1-4]\s+(woman|women|man|men|person|people|female|females|male|males)\s*:/, with: { String($0.output.1) + ":" })
        return text
    }

    /// The ages in an AGES answer. A decade answer counts by its part ("early 20s" 22, "mid 20s" 25,
    /// "late 20s" or bare "20s" 28 for late, 25 for bare); a range counts by its lower end ("25-30" 25).
    /// Before build 98 "late 20s" read as 20 and threw away her photos.
    public static func readAges(_ value: String) -> [Int] {
        var text = value.lowercased()
        var ages: [Int] = []
        for match in text.matches(of: /(early|mid|late)?[ -]?(\d{2})'?s\b/) {
            let decade = Int(match.output.2) ?? 0
            switch match.output.1.map(String.init) {
            case "early": ages.append(decade + 2)
            case "late": ages.append(decade + 8)
            default: ages.append(decade + 5)
            }
        }
        text = text.replacing(/(early|mid|late)?[ -]?\d{2}'?s\b/, with: " ")
        for match in text.matches(of: /(\d+)\s*(?:-|to|–)\s*(\d+)/) {
            if let low = Int(match.output.1) { ages.append(low) }
        }
        text = text.replacing(/(\d+)\s*(?:-|to|–)\s*(\d+)/, with: " ")
        ages += text.matches(of: /\d+/).compactMap { Int($0.output) }
        return ages
    }
}

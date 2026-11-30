import Foundation

/// Builds every image prompt. Hard-coded rule: every image is of an adult.
///
/// - Adult descriptors are always put first.
/// - Any description or appearance that mentions a minor, or an age under 18, is refused.
/// - Terms for minors are always in the negative prompt.
public enum ImagePrompt {
    public static let adultPrefix = "photo of an adult woman, grown adult, mature adult features"

    public static let negative = [
        "child", "children", "kid", "teen", "teenager", "minor", "underage", "young-looking",
        "childlike", "baby face", "school uniform", "petite child body",
        "deformed", "disfigured", "distorted face", "asymmetric eyes", "bad anatomy", "bad proportions",
        "extra limbs", "extra fingers", "missing fingers", "fused fingers", "mutated hands", "long neck",
        "blurry", "out of focus", "lowres", "low quality", "jpeg artifacts", "noise", "grainy",
        "harsh lighting", "overexposed", "underexposed", "oversaturated", "flat lighting",
        "cartoon", "3d render", "plastic skin", "watermark", "signature", "text", "logo", "frame",
    ].joined(separator: ", ")

    /// Default look: a clean, natural photo.
    public static let photoStyle = "natural soft light, sharp focus, detailed skin, high quality photo"
    /// With her reference photo set: a softer, illustrated portrait look that sits well with image-to-image.
    public static let referenceStyle = "soft portrait, gentle diffused light, soft focus background, delicate illustrated style, painterly, high quality"

    /// Words that make a request refused outright.
    static let blockedTerms: [String] = [
        "child", "children", "kid", "kids", "minor", "minors", "underage", "under age", "under-age",
        "teen", "teens", "teenage", "teenager", "preteen", "pre-teen", "tween", "adolescent", "juvenile",
        "infant", "toddler", "baby", "babies", "little girl", "little boy", "young girl", "young boy",
        "schoolgirl", "school girl", "schoolboy", "loli", "lolita", "shota", "jailbait", "pubescent",
        "prepubescent", "elementary school", "middle school", "high school", "highschool", "girl scout",
        "daughter", "son", "niece", "nephew",
    ]

    public enum Outcome: Equatable, Sendable {
        case ok(prompt: String, negative: String)
        case refused
    }

    /// True when the text mentions a minor or an age under 18.
    public static func mentionsMinor(_ text: String) -> Bool {
        let lower = " " + text.lowercased()
            .replacingOccurrences(of: "[^a-z0-9\\- ]", with: " ", options: .regularExpression) + " "
        for term in blockedTerms where lower.contains(" \(term) ") || lower.contains(" \(term)s ") {
            return true
        }
        // "16 years old", "16-year-old", "16yo", "aged 16", "age 16"
        let agePatterns = [
            "\\b([0-9]|1[0-7])\\s*(-\\s*)?(years?|yrs?|y)\\s*(-\\s*)?old\\b",
            "\\b([0-9]|1[0-7])\\s*(yo|y o)\\b",
            "\\bage(d)?\\s+([0-9]|1[0-7])\\b",
        ]
        for pattern in agePatterns where lower.range(of: pattern, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    /// CLIP reads about 77 tokens, so the scene is kept short.
    static func clip(_ text: String, words: Int) -> String {
        text.split(whereSeparator: \.isWhitespace).prefix(words).joined(separator: " ")
    }

    public static func build(appearance: String, scene: String, hasReference: Bool = false) -> Outcome {
        let appearance = appearance.trimmingCharacters(in: .whitespacesAndNewlines)
        let scene = scene.trimmingCharacters(in: .whitespacesAndNewlines)
        if mentionsMinor(appearance) || mentionsMinor(scene) { return .refused }
        let style = hasReference ? referenceStyle : photoStyle
        let parts = [adultPrefix, clip(appearance, words: 25), clip(scene, words: 25), style]
            .filter { !$0.isEmpty }
        return .ok(prompt: parts.joined(separator: ", "), negative: negative)
    }

    // MARK: Photo markers in her replies

    /// She ends a message with `[photo: …]` when she sends a photo.
    public static let markerInstruction = """
    You can send him photos of yourself. When you send one, or when he asks for one, end your message \
    with one line in this exact form: [photo: short visual description of the photo, under 30 words]. \
    Describe only what the camera sees. Every photo shows you as the adult woman you are.
    """

    public static let requestInstruction = """
    He asked you for a photo. Reply with only a short visual description of the photo you send him, \
    under 30 words, describing what the camera sees. It shows you as the adult woman you are.
    """

    /// Splits a reply into its text and the photo description, if any.
    public static func extractMarker(_ reply: String) -> (text: String, photo: String?) {
        guard let range = reply.range(of: "\\[photo:[^\\]]*\\]?", options: [.regularExpression, .caseInsensitive]) else {
            return (reply, nil)
        }
        var description = String(reply[range])
        description = description.replacingOccurrences(of: "^\\[photo:", with: "", options: [.regularExpression, .caseInsensitive])
        description = description.replacingOccurrences(of: "\\]$", with: "", options: .regularExpression)
        var text = reply
        text.removeSubrange(range)
        let photo = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), photo.isEmpty ? nil : photo)
    }
}

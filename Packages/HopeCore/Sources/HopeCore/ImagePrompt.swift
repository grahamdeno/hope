import Foundation

/// Builds every image prompt. Hard-coded rule: every image is of an adult.
///
/// - Adult descriptors are always put first.
/// - Any description or appearance that mentions a minor, or an age under 18, is refused.
/// - Terms for minors are always in the negative prompt.
public enum ImagePrompt {
    /// Always first. Short on purpose: CLIP reads only 77 tokens, and his request has to fit after it.
    public static let adultPrefix = "adult woman, grown adult"

    /// Minor terms come first so they always survive CLIP's 77-token cut.
    static let negativeMinorTerms = [
        "child", "children", "kid", "teen", "teenager", "minor", "underage", "young-looking", "childlike", "baby face",
    ]
    /// Keeps the camera from defaulting to a face crop unless he asked for one.
    static let negativeFramingTerms = ["close-up", "headshot", "cropped head", "cut off"]
    static let negativeQualityTerms = [
        "deformed", "disfigured", "bad anatomy", "bad hands", "extra fingers", "extra limbs", "mutated",
        "blurry", "lowres", "low quality", "jpeg artifacts", "harsh lighting", "overexposed", "oversaturated",
        "plastic skin", "watermark", "text", "logo",
    ]

    /// The default negative prompt (for a full or waist-up shot), already within CLIP's budget.
    public static var negative: String { negative(for: .fullBody) }

    public static func negative(for framing: Framing) -> String {
        let terms = negativeMinorTerms + (framing == .closeUp ? [] : negativeFramingTerms) + negativeQualityTerms
        return fit(terms, budget: clipBudget)
    }

    /// Default look: a clean, natural photo. No framing words; framing comes from the request.
    public static let photoStyle = "natural light, sharp focus, detailed, photo"
    /// With her reference photo set: a softer illustrated look that sits well with image-to-image.
    public static let referenceStyle = "soft illustrated style, gentle diffused light, painterly"

    /// How much of her is in the picture.
    public enum Framing: String, Sendable, Equatable {
        case closeUp, waistUp, fullBody

        public var keywords: String {
            switch self {
            case .closeUp: "close-up"
            case .waistUp: "waist up shot, upper body"
            case .fullBody: "full body shot, whole figure in frame"
            }
        }
    }

    /// Framing from his literal request first, then her scene description. Unspecified means full body.
    public static func framing(request: String?, scene: String) -> Framing {
        explicitFraming(request ?? "") ?? explicitFraming(scene) ?? .fullBody
    }

    static func explicitFraming(_ text: String) -> Framing? {
        let lower = " " + text.lowercased() + " "
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        if has("\\b(full[ -]?body|full[ -]?length|head to toe|whole body|entire body|head-to-toe|from head to)\\b") { return .fullBody }
        if has("\\b(waist[ -]?up|half[ -]?body|upper body|from the waist|medium shot|mid[ -]?shot|chest up)\\b") { return .waistUp }
        if has("\\b(close[ -]?up|closeup|headshot|head shot|portrait|your face|just your face|face shot)\\b") { return .closeUp }
        return nil
    }

    // MARK: CLIP budget

    /// CLIP's limit is 77 tokens including the start and end tokens.
    public static let clipBudget = 75

    /// A conservative stand-in for CLIP's tokenizer: every word is at least one token, long words count
    /// as two, and punctuation counts as one. Real counts are equal or lower, so text that fits here fits CLIP.
    public static func clipTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        let lower = text.lowercased()
        let pattern = /[a-z]+|[0-9]+|[^\sa-z0-9]/
        for match in lower.matches(of: pattern) {
            let piece = String(match.output)
            tokens.append(piece)
            if piece.count > 8 { tokens.append("##") }
        }
        return tokens
    }

    static func clipCount(_ text: String) -> Int { clipTokens(text).count }

    /// Joins terms with commas, keeping as many as fit, in order.
    static func fit(_ terms: [String], budget: Int) -> String {
        var kept: [String] = []
        for term in terms {
            let candidate = (kept + [term]).joined(separator: ", ")
            if clipCount(candidate) > budget { break }
            kept.append(term)
        }
        return kept.joined(separator: ", ")
    }

    /// The words of his request that describe the picture (drops "can you send me a pic" and the like).
    public static func requestTerms(_ request: String) -> String {
        let filler: Set<String> = [
            "i", "me", "my", "you", "your", "yourself", "u", "ur", "can", "could", "would", "will", "please", "pls",
            "send", "show", "take", "share", "give", "get", "a", "an", "the", "of", "to", "for", "pic", "pics",
            "picture", "pictures", "photo", "photos", "selfie", "selfies", "snap", "some", "another", "one", "more",
            "want", "wanna", "see", "let", "lemme", "now", "right", "just", "so", "and", "maybe", "love", "id", "i'd",
            "like", "babe", "baby", "hun", "honey", "darling", "sweetie", "hey", "ok", "okay", "is", "are", "be",
            "what", "how", "do", "don't", "that", "this", "it", "too", "really", "?", "!", ".", ",",
        ]
        let words = request.lowercased()
            .replacingOccurrences(of: "[^a-z0-9' -]", with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !filler.contains($0) }
        return words.prefix(16).joined(separator: " ")
    }

    /// Addressing her as "baby" or "babe" is not about a minor; only that use is removed before the check.
    static func withoutPetNames(_ text: String) -> String {
        text.replacingOccurrences(of: "(^|[,.!?]\\s*)(baby|babe)\\b|\\b(baby|babe)\\s*([,.!?]|$)", with: "$1$4", options: [.regularExpression, .caseInsensitive])
    }

    /// Takes the first words of `text` that fit in `budget` tokens.
    static func clipWords(_ text: String, budget: Int) -> String {
        var kept: [Substring] = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            if clipCount((kept + [word]).joined(separator: " ")) > budget { break }
            kept.append(word)
        }
        return kept.joined(separator: " ")
    }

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

    /// Builds the prompt in priority order so nothing important is cut by CLIP's 77-token limit:
    /// adult descriptors, framing, his request, her scene description, her appearance, then style.
    /// No portrait or headshot words unless he asked for them.
    public static func build(appearance: String, scene: String, request: String? = nil, hasReference: Bool = false) -> Outcome {
        let appearance = appearance.trimmingCharacters(in: .whitespacesAndNewlines)
        let scene = scene.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = (request ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if mentionsMinor(appearance) || mentionsMinor(scene) || mentionsMinor(withoutPetNames(request)) { return .refused }
        let shot = framing(request: request, scene: scene)

        var parts = [adultPrefix, shot.keywords]
        func used() -> Int { clipCount(parts.joined(separator: ", ")) }
        func add(_ text: String, cap: Int) {
            guard !text.isEmpty else { return }
            let room = min(cap, clipBudget - used() - 1)
            guard room > 2 else { return }
            let piece = clipWords(text, budget: room)
            if !piece.isEmpty { parts.append(piece) }
        }
        add(requestTerms(request), cap: 20)
        add(scene, cap: 22)
        add(appearance, cap: 18)
        let style = hasReference ? referenceStyle : photoStyle
        if used() + clipCount(style) + 1 <= clipBudget { parts.append(style) }
        return .ok(prompt: parts.joined(separator: ", "), negative: negative(for: shot))
    }

    // MARK: Photo markers in her replies

    /// She ends a message with `[photo: …]` when she sends a photo.
    public static let markerInstruction = """
    You can send him photos of yourself. When you send one, or when he asks for one, end your message \
    with one line in this exact form: [photo: short visual description of the photo, under 30 words]. \
    Follow what he asked for. Say the framing first (full body, waist up, or close-up only if he asked \
    for your face), then outfit, setting, pose and lighting. Describe only what the camera sees. Every \
    photo shows you as the adult woman you are.
    """

    public static let requestInstruction = """
    He asked you for a photo. Reply with only a short visual description of the photo you send him, \
    under 30 words, following what he asked for: framing first (full body, waist up, or close-up only if \
    he asked for your face), then outfit, setting, pose and lighting. It shows you as the adult woman you are.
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

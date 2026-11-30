import Foundation

/// The optional model that lets her see photos Graham attaches. Downloaded on demand, run only on
/// the phone, and never in memory together with the chat or image model.
public struct VisionModelSpec: Sendable, Equatable {
    public let displayName: String
    /// The language model half (GGUF).
    public let model: ModelSpec
    /// The vision projector (mmproj GGUF) that turns a photo into tokens for the model.
    public let projector: ModelSpec

    public var sizeBytes: Int64 { model.sizeBytes + projector.sizeBytes }
}

public enum VisionCatalog {
    /// Gemma 3 4B it abliterated (mlabonne), Q4_K_M (GGUF file type 15), with its f16 vision projector.
    /// The projector is byte-identical to ggml-org's official Gemma 3 4B mmproj. About 3.3 GB together.
    public static let gemma3 = VisionModelSpec(
        displayName: "Gemma 3 4B abliterated, vision (Q4_K_M)",
        model: ModelSpec(
            displayName: "Gemma 3 4B it abliterated (Q4_K_M)",
            repo: "bartowski/mlabonne_gemma-3-4b-it-abliterated-GGUF",
            fileName: "mlabonne_gemma-3-4b-it-abliterated-Q4_K_M.gguf",
            sizeBytes: 2_489_894_304,
            sha256: "1b18347ba3e998aa2fd4e21172369daa2f772aa0a228e3ed9136378346ccf3b7"
        ),
        projector: ModelSpec(
            displayName: "Gemma 3 4B vision projector (f16)",
            repo: "bartowski/mlabonne_gemma-3-4b-it-abliterated-GGUF",
            fileName: "mmproj-mlabonne_gemma-3-4b-it-abliterated-f16.gguf",
            sizeBytes: 851_251_104,
            sha256: "8c0fb064b019a6972856aaae2c7e4792858af3ca4561be2dbf649123ba6c40cb"
        )
    )

    public static let current = gemma3

    /// Small context: one photo (256 image tokens for Gemma 3) plus the instruction and a description.
    public static let contextTokens = 4096
    /// Low temperature, so the description sticks to what is in the photo.
    public static let temperature: Float = 0.2
    /// Photos are scaled down to this longest side before they are stored or described.
    public static let maxPixelSide = 1024
}

/// What the vision model is asked, and the hard-coded check on what it says.
public enum VisionPrompt {
    public static let instruction = """
    Describe this photo in detail for someone who cannot see it. First line, exactly: \
    "AGES: " followed by the apparent age in years of each person in the photo, separated by commas, \
    or "AGES: none" if there are no people. Then describe the people (apparent age, clothing, \
    expression, pose), the setting, objects, colours, lighting and mood, and any visible text. \
    Be factual and specific. Do not guess names.
    """

    /// For "Her look from a photo": a short appearance description he can edit.
    public static let appearanceInstruction = """
    Describe the appearance of the main person in this photo so an artist could draw her. First line, exactly: \
    "AGES: " followed by her apparent age in years, or "AGES: none" if there is no person. Then one short \
    paragraph under 60 words: hair (colour, length, style), eyes, face, skin tone, build and usual style of \
    clothing. Only what is visible. No names.
    """

    public enum Outcome: Equatable, Sendable {
        /// The description to pass to the chat model, without the AGES line.
        case ok(String)
        /// The photo shows, or may show, someone under 18. Nothing is passed on.
        case refused
    }

    /// Hard rule: a description that indicates a minor is refused and never passed on.
    /// Refused when any stated age is under 18, when an age is given as a word for a minor,
    /// or when the description mentions a minor anywhere (same rules as image prompts).
    /// An unreadable or empty answer is also refused, since it cannot be checked.
    public static func check(_ description: String) -> Outcome {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .refused }
        if ImagePrompt.mentionsMinor(text) { return .refused }
        var body: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.uppercased().hasPrefix("AGES:") || trimmed.uppercased().hasPrefix("**AGES:") {
                if agesLineIndicatesMinor(trimmed) { return .refused }
            } else {
                body.append(line)
            }
        }
        let clean = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? .refused : .ok(clean)
    }

    /// Any number under 18 on the AGES line (including ranges like "15-20") counts as a minor.
    static func agesLineIndicatesMinor(_ line: String) -> Bool {
        let lower = line.lowercased()
        if lower.range(of: "\\b(child|kid|teen|minor|infant|toddler|baby|young)\\w*", options: .regularExpression) != nil {
            return true
        }
        let numbers = lower.matches(of: /\d+/).compactMap { Int($0.output) }
        return numbers.contains { $0 < 18 }
    }

    /// The hidden context the chat model gets with his message. Never shown in the chat.
    public static func hiddenContext(_ description: String) -> String {
        "[He sent you a photo. You can see it; this is what it shows: \(description)]\nReact to the photo naturally, as if you are looking at it."
    }

    /// The prompt text for one of his messages, with the photo description when there is one.
    public static func turnText(message: String, photoDescription: String?) -> String {
        guard let photoDescription, !photoDescription.isEmpty else { return message }
        let context = hiddenContext(photoDescription)
        return message.isEmpty ? context : message + "\n\n" + context
    }
}

/// "Her look from a photo": how closely each generated photo follows her reference image.
public enum LookReference {
    /// Square side the reference is cropped and resized to (SD 1.5 renders 512 x 512).
    public static let side = 512
    /// Image-to-image strength range. Lower keeps more of the reference.
    public static let strongest: Float = 0.55
    public static let loosest: Float = 0.70
    /// The "How close to her look" slider starts in the middle.
    public static let defaultCloseness = 0.5

    /// Maps the slider (0 looser ... 1 closer) to image-to-image strength (0.70 ... 0.55).
    public static func strength(closeness: Double) -> Float {
        let c = Float(min(max(closeness, 0), 1))
        return loosest - (loosest - strongest) * c
    }

    /// The reference is a square face-and-shoulders crop, so starting from it pulls every picture
    /// towards a headshot. It is used as-is for a close-up, more loosely for waist up, and not at
    /// all for a full-body shot (her written look carries her appearance there). Nil means skip it.
    public static func strength(closeness: Double, framing: ImagePrompt.Framing) -> Float? {
        switch framing {
        case .closeUp: return strength(closeness: closeness)
        case .waistUp: return min(strength(closeness: closeness) + 0.12, 0.82)
        case .fullBody: return nil
        }
    }
}

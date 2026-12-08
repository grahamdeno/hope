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
    "AGES: " followed by her apparent age in years, or "AGES: none" if there is no person. Then one line of \
    6 to 10 short comma-separated tags, no sentences, for example "dark wavy shoulder-length hair, green eyes": \
    hair (colour, length, style), eye colour, skin tone, build, one face detail, usual style of clothing. \
    Only what is visible. No names and no ages in the tags.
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

    /// His own photo in the chat (his rule: what he gives her is not evaluated). The one line that stays:
    /// a photo that shows, or may show, someone under 18 is refused when the description has a sexual word
    /// or the chat is intimate (`ChildrenGuard.intimateContext`). Everything else passes, minus the AGES line.
    /// An empty answer is still refused, since there is nothing to pass on.
    public static func checkSent(_ description: String, intimate: Bool) -> Outcome {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .refused }
        // Minor words and ages only: "baby" (as in baby blue) and family words don't count here.
        var minor = ImagePrompt.mentionsMinorTerms(text, countBaby: false)
        var body: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.uppercased().hasPrefix("AGES:") || trimmed.uppercased().hasPrefix("**AGES:") {
                if agesLineIndicatesMinor(trimmed, countYoung: false) { minor = true }
            } else {
                body.append(line)
            }
        }
        if minor, intimate || ChildrenGuard.containsAny(ChildrenGuard.normalized(text), ChildrenGuard.sexualTerms) {
            return .refused
        }
        let clean = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? .refused : .ok(clean)
    }

    /// Any number under 18 on the AGES line (including ranges like "15-20") counts as a minor.
    /// `countYoung` false (his own photos): "young woman, 25" is judged by its numbers, not the word.
    static func agesLineIndicatesMinor(_ line: String, countYoung: Bool = true) -> Bool {
        let lower = line.lowercased()
        let words = countYoung ? "child|kid|teen|minor|infant|toddler|baby|young" : "child|kid|teen|minor|infant|toddler|baby"
        if lower.range(of: "\\b(\(words))\\w*", options: .regularExpression) != nil {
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
    public static let strongest: Float = 0.68
    public static let loosest: Float = 0.82

    /// Maps the slider (0 looser ... 1 closer) to image-to-image strength (0.82 ... 0.68). Below about
    /// 0.7 the reference's pose and setting win over what he asked for, so the range stays above it.
    public static func strength(closeness: Double) -> Float {
        let c = Float(min(max(closeness, 0), 1))
        return loosest - (loosest - strongest) * c
    }

    /// At most this many reference photos.
    public static let maxReferences = 6

    /// The reference whose framing matches the photo being made, or nil for plain text-to-image
    /// (with her saved seed). Only an exact match is used: a close-up reference would pull a
    /// full-body picture into a headshot, and the other way round. With several matches the seed
    /// picks one, so the same seed always starts from the same reference.
    public static func pick(_ references: [LookRef], for framing: ImagePrompt.Framing, seed: UInt32) -> LookRef? {
        let matches = references.filter { $0.framing == framing }
        guard !matches.isEmpty else { return nil }
        return matches[Int(seed % UInt32(matches.count))]
    }
}

/// One reference photo for her look, tagged by how much of her it shows.
public struct LookRef: Codable, Equatable, Sendable, Identifiable {
    /// File inside Application Support/Hope/Images.
    public var fileName: String
    /// Nil until tagged, by the vision model or by hand. Untagged photos are never used as a start image.
    public var framing: ImagePrompt.Framing?
    /// True when the vision model chose the tag (a hand tag is never overwritten).
    public var taggedByVision: Bool

    public var id: String { fileName }

    public init(fileName: String, framing: ImagePrompt.Framing? = nil, taggedByVision: Bool = false) {
        self.fileName = fileName
        self.framing = framing
        self.taggedByVision = taggedByVision
    }
}

extension VisionPrompt {
    /// Looks at one reference photo: the age check plus how much of her it shows.
    public static let framingInstruction = """
    Look at the main person in this photo. Answer with exactly two lines. First line: "AGES: " followed by \
    her apparent age in years, or "AGES: none" if there is no person. Second line: "FRAMING: " followed by \
    exactly one of close-up (face, or head and shoulders), waist-up (head to waist or hips), or full-body \
    (most or all of her body, down to the knees or feet).
    """

    /// Reads the FRAMING line of an answer to `framingInstruction`.
    public static func framingTag(_ answer: String) -> ImagePrompt.Framing? {
        for line in answer.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " *"))
            guard trimmed.uppercased().hasPrefix("FRAMING:") else { continue }
            let value = trimmed.dropFirst("FRAMING:".count).lowercased()
            if value.contains("full") { return .fullBody }
            if value.contains("waist") || value.contains("half") || value.contains("upper") { return .waistUp }
            if value.contains("close") || value.contains("face") || value.contains("head") { return .closeUp }
        }
        return nil
    }

    /// Writes her look from all her reference photos at once (they are passed in one prompt).
    public static func combinedAppearanceInstruction(count: Int) -> String {
        guard count > 1 else { return appearanceInstruction }
        return """
        These \(count) photos all show the same woman. First line, exactly: "AGES: " followed by her apparent \
        age in years in each photo, separated by commas, or "AGES: none" if there is no person. Then one line \
        of 6 to 10 short comma-separated tags, no sentences, so an artist could draw her: hair (colour, length, \
        style), eye colour, skin tone, build, one face detail, usual style of clothing. Only what the photos \
        agree on. No names and no ages in the tags.
        """
    }
}

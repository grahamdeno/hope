import Foundation

/// Neutral style, pose, framing and setting tags read by the on-device vision model from a photo
/// that has no recipe (his own uploads, pasted or downloaded images). When he hearts one, the tags
/// are its preference signal for chat and scheduled photos.
public enum StyleTags {
    public static let instruction = """
    Look at this image. Answer with exactly two lines. First line: "AGES: " followed by the apparent age \
    in years of each person, or "AGES: none" if there is no person. Second line: "TAGS: " followed by up to \
    12 short comma-separated tags describing only the visual style, lighting, framing, camera angle, pose, \
    clothing and setting. No names, no guesses about who it is.
    """

    public static let maxTags = 12

    /// The tags from an answer, or nil when the age check refuses it or there are none.
    public static func parse(_ answer: String) -> String? {
        guard case .ok = VisionPrompt.check(answer) else { return nil }
        for line in answer.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " *"))
            guard trimmed.uppercased().hasPrefix("TAGS:") else { continue }
            let tags = trimmed.dropFirst("TAGS:".count)
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".\"'"))).lowercased() }
                .filter { !$0.isEmpty && $0.count <= 40 }
            var seen = Set<String>()
            let unique = tags.filter { seen.insert($0).inserted }.prefix(maxTags)
            guard !unique.isEmpty else { return nil }
            let joined = unique.joined(separator: ", ")
            return ImagePrompt.mentionsMinor(joined) ? nil : joined
        }
        return nil
    }

    /// A recipe stand-in for a hearted image with tags only (no seed of its own).
    public static func recipe(tags: String, seed: UInt32) -> PhotoRecipe {
        PhotoRecipe(prompt: tags, negative: "", scene: tags, request: tags, framing: "", seed: seed,
                    model: "", steps: 0, guidance: 0, size: 0, roomID: nil)
    }
}

/// Checks on images he brings in from a link or the clipboard.
public enum ImageImport {
    public static let maxBytes = 40 * 1024 * 1024

    public enum Kind: Equatable { case gif, png, jpeg, heic, webp }

    /// The kind of image from its first bytes, or nil if it isn't one.
    public static func kind(_ data: Data) -> Kind? {
        let b = [UInt8](data.prefix(16))
        guard b.count >= 12 else { return nil }
        if b[0] == 0x47, b[1] == 0x49, b[2] == 0x46, b[3] == 0x38 { return .gif }       // GIF8
        if b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return .png }
        if b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return .jpeg }
        if b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46, b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return .webp }
        if b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 { return .heic }      // ftyp
        return nil
    }

    /// A link he typed or pasted: https only (http is upgraded), with a host, no credentials.
    public static func link(_ text: String) -> URL? {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.lowercased().hasPrefix("http://") { raw = "https://" + raw.dropFirst("http://".count) }
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// Frame delay clamp for GIFs he makes (seconds).
    public static func clampDelay(_ seconds: Double) -> Double { min(max(seconds, 0.02), 5) }
}

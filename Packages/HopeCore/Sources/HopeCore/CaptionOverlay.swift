import Foundation

/// Captioned photos (in the Studio, never in the chat): text is drawn onto the finished picture,
/// because Stable Diffusion can't draw letters.
public enum CaptionOverlay {
    public enum Position: String, Codable, Sendable, CaseIterable {
        case top, bottom

        public var label: String { self == .top ? "Top" : "Bottom" }
    }

    /// Longest caption kept.
    public static let maxLength = 120

    /// The caption he typed, kept verbatim (only trimmed, outer quotes removed, capped).
    public static func verbatim(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2, let first = t.first, let last = t.last, "\"“'".contains(first), "\"”'".contains(last) {
            t = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(t.prefix(maxLength))
    }

    /// For her to write one.
    public static func writeInstruction(description: String) -> String {
        """
        He's making a captioned photo of you: \(description). Write only the caption text that goes on \
        the photo, in your voice: under 10 words, punchy, playful or flirty. No quotes, no hashtags, no \
        description of the photo.
        """
    }

    /// Her caption, cleaned to one short line. Nil if nothing usable is left or it mentions a minor.
    public static func cleanWritten(_ raw: String) -> String? {
        ImagePrompt.cleanCaption(raw).map { String($0.prefix(maxLength)) }
    }

    /// Font size for a caption on an image `width` points wide: large for a few words, smaller for more,
    /// never below a readable floor. The renderer shrinks further if the text still doesn't fit.
    public static func startingFontSize(width: Double, text: String) -> Double {
        let words = max(1, text.split(whereSeparator: \.isWhitespace).count)
        let scale = words <= 3 ? 0.13 : words <= 6 ? 0.11 : words <= 10 ? 0.09 : 0.075
        return max(width * 0.045, width * scale)
    }

    /// The text box may take at most this share of the image height.
    public static let maxHeightShare = 0.32
}

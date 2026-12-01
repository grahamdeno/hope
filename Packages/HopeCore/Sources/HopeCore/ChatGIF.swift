import Foundation

/// Turning a photo in the chat into a short GIF: a few image-to-image variations of that photo at
/// low strength, same prompt and look, seeds from one family, so the frames stay alike and the
/// picture seems to move.
public enum ChatGIF {
    /// Frames per GIF. Each is one image-to-image render, so this is the main cost.
    public static let frameCount = 5
    /// Image-to-image strength: low keeps the photo; enough to make each frame a little different.
    public static let strength: Float = 0.35
    /// Seconds per frame; the GIF loops forever.
    public static let frameDelay = 0.22
    /// Longest side of the frames written into the GIF.
    public static let frameSide = 512

    /// Seeds for the frames: the photo's own seed and its next neighbours (one family).
    public static func seeds(base: UInt32, count: Int = frameCount) -> [UInt32] {
        (0..<max(0, count)).map { base &+ UInt32($0) }
    }

    /// True when a typed message asks to turn a photo into a GIF ("turn this into a gif",
    /// "make it a gif", "can you animate this", "gif it").
    public static func isAsk(_ text: String) -> Bool {
        let t = " " + text.lowercased().replacingOccurrences(of: "[^a-z0-9' ]", with: " ", options: .regularExpression) + " "
        let mentionsGIF = t.contains(" gif ") || t.contains(" gifs ")
        let animate = t.contains(" animate ") || t.contains(" animated ") || t.contains(" make it move ") || t.contains(" make this move ")
        let refersToPhoto = [" this ", " it ", " that ", " the photo ", " the picture ", " your photo ", " my photo ", " the pic "].contains { t.contains($0) }
        let verb = [" turn ", " make ", " convert ", " change ", " into ", " as a ", " gif it ", " can you ", " could you ", " please "].contains { t.contains($0) }
        if mentionsGIF { return verb || refersToPhoto || t.trimmingCharacters(in: .whitespaces) == "gif" }
        return animate && refersToPhoto
    }
}

import Foundation

/// Her stash (his request): the photos and clips of her already on the phone (Her album, filled from
/// his Photos or Import a zip) are what she sends first, at random, instead of drawing a new picture.
/// Nothing repeats until everything has been sent once; then round 2, 3 and on, with new imports first. She draws a new one only when the stash is
/// empty (or the switch is off); what he asks for with the camera button is always drawn.
public enum HerStash {
    public static let sentKey = "herStashSentCounts"
    public static let onKey = "herStashFirst"

    public enum Kind: String, Equatable, Sendable { case picture, gif, video }

    public static func kind(ofExtension ext: String) -> Kind? {
        switch ext.lowercased() {
        case "mp4", "mov", "m4v": .video
        case "gif": .gif
        case "png", "jpg", "jpeg", "heic", "webp": .picture
        default: nil
        }
    }

    /// One file from those sent the fewest times so far, and the counts after it. So she goes through
    /// everything once, then a second round, a third and on (his request); files he imports later have
    /// been sent 0 times, so they all go out before any repeat. Names no longer in the album drop out.
    public static func pick(from files: [String], counts: [String: Int], random: Int) -> (file: String, counts: [String: Int])? {
        let usable = files.filter { kind(ofExtension: ($0 as NSString).pathExtension) != nil }
        guard !usable.isEmpty else { return nil }
        var kept = counts.filter { usable.contains($0.key) }
        let fewest = usable.map { kept[$0] ?? 0 }.min() ?? 0
        let fresh = usable.filter { (kept[$0] ?? 0) == fewest }
        let file = fresh[((random % fresh.count) + fresh.count) % fresh.count]
        kept[file, default: 0] += 1
        return (file, kept)
    }

    /// Her line when her chat model isn't already loaded (a stash photo never loads a model).
    public static let lines = ["Thought of you.", "For you.", "Just for you.", "Missing you.", "Something for later.", "Hi, you."]

    public static func line(random: Int) -> String { lines[((random % lines.count) + lines.count) % lines.count] }

    /// For the chat model when it is already loaded: one short line to go with her own photo or clip.
    public static func instruction(kind: Kind) -> String {
        let noun = switch kind { case .picture: "a photo of yourself"; case .gif, .video: "a short clip of yourself" }
        return """
        You're sending him \(noun) on your own, to surprise him. He can see it, so do not describe it. Write only \
        the short message you send with it, in your own voice: one line, under 12 words, warm and playful. No \
        brackets, no quotes.
        """
    }
}

import Foundation

/// Her stash (his request): the photos and clips of her already on the phone (Her album, filled from
/// his Photos or Import a zip) are what she sends first, at random, instead of drawing a new picture.
/// Nothing repeats until everything has been sent once. She draws a new one only when the stash is
/// empty (or the switch is off); what he asks for with the camera button is always drawn.
public enum HerStash {
    public static let sentKey = "herStashSent"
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

    /// One file not sent yet in this round, and the sent list after it. When every file has been
    /// sent, a new round starts (the list keeps only the new pick). Names no longer in the album drop out.
    public static func pick(from files: [String], sent: [String], random: Int) -> (file: String, sent: [String])? {
        let usable = files.filter { kind(ofExtension: ($0 as NSString).pathExtension) != nil }
        guard !usable.isEmpty else { return nil }
        let present = Set(usable)
        var done = sent.filter { present.contains($0) }
        var fresh = usable.filter { !done.contains($0) }
        if fresh.isEmpty { done = []; fresh = usable }
        let file = fresh[((random % fresh.count) + fresh.count) % fresh.count]
        return (file, done + [file])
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

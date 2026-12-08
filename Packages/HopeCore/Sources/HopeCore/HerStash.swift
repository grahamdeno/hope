import Foundation

/// Her secret stash (his request): the photos and clips he loads into Her (from his Photos or Import a
/// zip) stay hidden from him until she sends one in a message she writes first, oldest first. A file
/// counts as sent only once it is in the chat, and only then shows in Her pictures. When everything
/// has been sent, she goes round again at random. She draws a new one only when the album is empty (or
/// the switch is off); what he asks for with the camera button is always drawn.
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

    /// The next file to send. Unsent files go first, oldest first (file names start with the import
    /// time, so name order is import order): her secret stash (his request), each kept hidden until she
    /// sends it. Once everything has been sent, she goes round again: a random one among those sent the
    /// fewest times. Names no longer in the album drop out of the counts.
    public static func pick(from files: [String], counts: [String: Int], random: Int) -> (file: String, counts: [String: Int])? {
        let usable = files.filter { kind(ofExtension: ($0 as NSString).pathExtension) != nil }
        guard !usable.isEmpty else { return nil }
        var kept = counts.filter { usable.contains($0.key) }
        let file: String
        if let oldestUnsent = usable.sorted().first(where: { (kept[$0] ?? 0) == 0 }) {
            file = oldestUnsent
        } else {
            let fewest = usable.map { kept[$0] ?? 0 }.min() ?? 0
            let fresh = usable.filter { (kept[$0] ?? 0) == fewest }
            file = fresh[((random % fresh.count) + fresh.count) % fresh.count]
        }
        kept[file, default: 0] += 1
        return (file, kept)
    }

    /// Whether this file has been sent to him at least once. Only sent files show in Her pictures;
    /// the rest stay hidden in her stash until she sends them.
    public static func isRevealed(_ file: String, counts: [String: Int]) -> Bool { (counts[file] ?? 0) > 0 }

    /// How many files are still waiting in her stash (never sent).
    public static func waitingCount(_ files: [String], counts: [String: Int]) -> Int {
        files.filter { kind(ofExtension: ($0 as NSString).pathExtension) != nil && !isRevealed($0, counts: counts) }.count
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

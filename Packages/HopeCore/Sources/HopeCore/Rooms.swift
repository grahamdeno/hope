import Foundation

/// Rooms: photos of real rooms in his house, kept inside the app, used as the starting image so a
/// photo of her is set in that real space. No room photos ship with the app.
public enum Rooms {
    /// The rooms every library starts with (no photos). He can rename or delete them.
    public static let defaultNames = ["Bedroom", "Kitchen", "Living Room"]
    /// At most this many photos per room.
    public static let maxPhotos = 5
    /// Image-to-image strength from a room photo: low enough that the room is kept, high enough that
    /// she can be added into it.
    public static let strongest: Float = 0.55
    public static let loosest: Float = 0.70
    public static let defaultStrength: Float = 0.62

    /// The room his request names, if any ("in the kitchen", "on the bed in our bedroom"). The longest
    /// name wins ("Guest Bedroom" over "Bedroom"). Matching ignores case, spacing and a trailing "s".
    public static func named(in text: String, names: [String]) -> Int? {
        let haystack = " " + normalize(text) + " "
        let candidates = names.enumerated()
            .map { ($0.offset, normalize($0.element)) }
            .filter { !$0.1.isEmpty }
            .sorted { $0.1.count > $1.1.count }
        for (index, name) in candidates {
            let joined = name.replacingOccurrences(of: " ", with: "")
            for form in Set([name, joined]) where haystack.contains(" \(form) ") || haystack.contains(" \(form)s ") {
                return index
            }
        }
        return nil
    }

    static func normalize(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "[^a-z0-9' ]", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }

    /// Which of a room's photos to start from: fixed by the seed, so a re-render uses the same one.
    public static func photoIndex(count: Int, seed: UInt32) -> Int? {
        count > 0 ? Int(seed % UInt32(count)) : nil
    }

    /// The setting words added to the image prompt.
    public static func setting(_ name: String) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return clean.isEmpty ? "" : "in this \(clean)"
    }

    /// A room name: trimmed, one line, at most 40 characters. Nil when empty.
    public static func cleanName(_ raw: String) -> String? {
        let line = raw.split(separator: "\n").first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(40))
    }

    /// A room's mood, as he typed it: trimmed, spaces folded to one line, at most 160 characters.
    public static func cleanMood(_ raw: String) -> String {
        let line = raw.split(whereSeparator: \.isNewline).joined(separator: " ")
            .split(separator: " ").joined(separator: " ")
        return String(line.prefix(160))
    }

    /// The chat's turn note line for the room he picked: where they both are, and its mood when he
    /// gave one. Nil when no room is picked.
    public static func noteLine(name: String?, mood: String) -> String? {
        guard let name, let clean = cleanName(name) else { return nil }
        var line = "Right now you are both in the \(clean.lowercased())."
        let tone = cleanMood(mood)
        if !tone.isEmpty { line += " The mood in this room: \(tone)." }
        return line
    }

    /// For the vision model: are there people in the room photo? Rooms must be empty, so no one
    /// (and never a minor) can be carried into a generated picture.
    public static let peopleInstruction = """
    Look at this photo of a room. Count every person visible, including in pictures, posters, screens \
    or mirrors. Answer with one line only: PEOPLE: <number>
    """

    /// The count from the vision model's answer; nil when it didn't answer in the format.
    public static func peopleCount(_ answer: String) -> Int? {
        guard let range = answer.range(of: "PEOPLE:\\s*[0-9]+", options: [.regularExpression, .caseInsensitive]) else {
            if answer.range(of: "PEOPLE:\\s*(none|no one|nobody|zero)", options: [.regularExpression, .caseInsensitive]) != nil { return 0 }
            return nil
        }
        return Int(answer[range].filter(\.isNumber))
    }
}

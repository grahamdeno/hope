import Foundation

/// Hard rule (Graham, build 15): his children, and children at all, never appear anywhere in Hope:
/// not in her replies' memory, dated memories, photos, comics, captions or GIFs.
///
/// The repo never names anyone. Names he wants kept out are typed on the phone (Settings > Memory >
/// "Never mention") and live only there (`privateNames`); everything else is the general rule:
/// any child, and family words that mean children, refuse a picture or comic and are never stored.
public enum ChildrenGuard {
    /// Set by the app from what he typed on the phone. Matched as whole words, any case.
    nonisolated(unsafe) public static var privateNames: [String] = []

    /// Family words that mean children (on top of `ImagePrompt.blockedTerms`).
    static let familyTerms: [String] = [
        "sons", "daughters", "stepson", "stepdaughter", "stepkid", "stepkids", "stepchild", "stepchildren",
        "grandkid", "grandkids", "grandchild", "grandchildren", "grandson", "granddaughter",
        "papa", "my boys", "my girls", "our boys", "our girls", "his boys", "his girls",
        "plush dragon", "plush dragons", "stuffed dragon", "stuffed dragons",
        "kiddo", "kiddos", "little ones", "little one", "school run", "daycare", "nursery", "kindergarten", "playdate",
    ]

    /// Splits the names field: commas or new lines.
    public static func names(from field: String) -> [String] {
        field.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 2 }
    }

    static func normalized(_ text: String) -> String {
        " " + text.lowercased().replacingOccurrences(of: "[^a-z0-9\\- ]", with: " ", options: .regularExpression) + " "
    }

    /// Family words for children, or one of his private names.
    public static func mentionsFamily(_ text: String) -> Bool {
        let lower = normalized(text)
        for term in familyTerms where lower.contains(" \(term) ") { return true }
        for name in privateNames {
            let key = normalized(name).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            if lower.contains(" \(key) ") || lower.contains(" \(key)s ") { return true }
        }
        return false
    }

    /// Anything that brings children into it: a minor, a family word for children, or a private name.
    public static func mentions(_ text: String) -> Bool {
        ImagePrompt.mentionsMinor(text)
    }
}

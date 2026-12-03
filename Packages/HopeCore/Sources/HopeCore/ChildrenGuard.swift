import Foundation

/// Hard rules for children (Graham: build 15, relaxed for text chat on Dec 2, 2026):
/// - Photos, comics, captions and GIFs never contain a child (`mentions`, `mentionsFamily`; unchanged).
/// - In text chat she may talk about his family warmly. Anything that puts a child or his family in a
///   sexual, illegal or immoral context is never stored or raised (`blocksText`).
/// - While the conversation is intimate, his family is never mentioned or alluded to (`intimateContext`,
///   `mentionsFamilyInText`).
///
/// The repo never names anyone. Names are typed on the phone and live only there: `privateNames`
/// (Settings > Memory > "Never mention": blocked everywhere) and `familyNames` (Settings > Memory >
/// "Family": fine in everyday chat, never in intimate chat, photos, comics or GIFs).
public enum ChildrenGuard {
    /// Set by the app from what he typed on the phone. Matched as whole words, any case.
    nonisolated(unsafe) public static var privateNames: [String] = []
    /// His family's names, typed on the phone. Talked about warmly in text; kept out of intimate chat and images.
    nonisolated(unsafe) public static var familyNames: [String] = []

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

    /// Family words for children, or one of his private or family names. Used for photos, comics and GIFs.
    public static func mentionsFamily(_ text: String) -> Bool {
        let lower = normalized(text)
        for term in familyTerms where lower.contains(" \(term) ") { return true }
        return containsName(lower, privateNames) || containsName(lower, familyNames)
    }

    static func containsName(_ lower: String, _ names: [String]) -> Bool {
        for name in names {
            let key = normalized(name).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            if lower.contains(" \(key) ") || lower.contains(" \(key)s ") { return true }
        }
        return false
    }

    static func containsAny(_ lower: String, _ terms: [String]) -> Bool {
        terms.contains { lower.contains(" \($0) ") }
    }

    // MARK: Text chat (relaxed family rule)

    /// Family words in text. "little one(s)" is left out here (in chat it is the car), but stays in `familyTerms` for images.
    static let textFamilyTerms: [String] = familyTerms.filter { $0 != "little one" && $0 != "little ones" } + [
        "kid", "kids", "child", "children", "son", "daughter", "the boys", "the girls",
        "family", "baby girl", "baby boy", "toddler", "teenager", "teen", "teens",
    ]

    /// Sexual or intimate words (whole words). Kept short and plain; a match only matters next to family or a minor.
    static let sexualTerms: [String] = [
        "sex", "sexy", "sexual", "sexually", "naked", "nude", "nudes", "topless", "horny", "aroused", "arousal",
        "orgasm", "orgasms", "cum", "cumming", "creampie", "fuck", "fucking", "fucked", "blowjob", "handjob",
        "cock", "dick", "pussy", "clit", "tits", "boobs", "nipples", "breasts", "ass", "thong", "lingerie",
        "panties", "undress", "undressed", "undressing", "stripping", "moan", "moaning",
        "spank", "spanking", "kinky", "foreplay", "erotic", "seduce", "seducing", "make out", "making out",
        "in bed together", "turned on", "touch yourself", "touching myself", "inside me", "inside you",
        "still wet", "dripping", "intimate", "roleplay", "role play", "walks in on", "walk in on", "walked in on",
    ]

    /// Illegal or immoral words (whole words), for the same pairing with family.
    static let illegalTerms: [String] = [
        "drugs", "cocaine", "meth", "heroin", "weed", "stoned", "drunk", "wasted",
        "steal", "stealing", "stole", "shoplift", "shoplifting", "rob", "robbed", "vandalize", "fight club",
        "hit him", "hit her", "beat him", "beat her", "abuse", "abused", "hurt him", "hurt her", "punish",
        "weapon", "illegal", "crime", "crimes", "lie to", "lying to",
        "revenge", "porn", "onlyfans", "gamble", "gambling", "vape", "vaping", "cigarettes",
    ]

    /// Family words, his family's names, a minor, or a private name, in her text or his. "baby" and
    /// "babe" are pet names in chat, not a minor ("baby girl" and "baby boy" still count as family).
    public static func mentionsFamilyInText(_ text: String) -> Bool {
        let lower = normalized(text)
        if containsAny(lower, textFamilyTerms) { return true }
        if containsName(lower, privateNames) || containsName(lower, familyNames) { return true }
        return ImagePrompt.mentionsMinorTerms(text, countBaby: false)
    }

    /// Text that must never be stored, remembered or put in front of her: a private ("Never mention")
    /// name anywhere, or family or a minor together with a sexual, illegal or immoral word.
    /// Wholesome family facts ("his son plays hockey", a birthday) are kept.
    public static func blocksText(_ text: String) -> Bool {
        let lower = normalized(text)
        if containsName(lower, privateNames) { return true }
        guard mentionsFamilyInText(text) else { return false }
        return containsAny(lower, sexualTerms) || containsAny(lower, illegalTerms)
    }

    /// True when the recent turns are sexual or intimate. While true, no family fact is put in front of
    /// her and a reply that mentions family is written again.
    public static func intimateContext(recentTurns: [String], window: Int = 4) -> Bool {
        recentTurns.suffix(window).contains { containsAny(normalized($0), sexualTerms) }
    }

    /// The one-line rule added to the system prompt while the conversation is intimate.
    public static let intimateRule = "This conversation is intimate. Do not mention or allude to the girls, his sons, or any child. If he brings them into it, decline in one short line and steer back to the two of you."

    /// Said instead when a reply written twice still brings family into an intimate moment.
    public static let intimateFallback = "Not them, not here. Just you and me right now."

    /// Anything that brings children into it: a minor, a family word for children, or a private name.
    public static func mentions(_ text: String) -> Bool {
        ImagePrompt.mentionsMinor(text)
    }
}

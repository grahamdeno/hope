import Foundation

/// The man in her photos is him. His look comes from Settings > Her camera > "Your look" (typed on the phone).
/// His skin tone has to reach the image model every time a man is drawn: when it was missing (an empty look,
/// or a look with only hair and build), the model picked the man's skin tone itself.
public enum HisLook {
    /// Used when "Your look" is empty, and put in front of a typed look that names no skin tone (his call: he is white).
    public static let defaultTone = "white man"
    public static let defaultLook = defaultTone

    /// Words that name a skin tone or ethnicity.
    static let tonePattern = "\\b(white|caucasian|european|black|african|asian|latino|latina|hispanic|indian|arab|pale|fair|light|tan|tanned|olive|brown|dark)[- ]?(skin(ned)?|complexion|man|male|guy)\\b|\\b(caucasian|european|african|asian|latino|hispanic|middle eastern)\\b"
    /// Light tones: these get the dark-skin negative.
    static let lightPattern = "\\b(white|caucasian|european|pale|fair|light)\\b"

    /// His look as the prompt uses it: never empty, and always with a skin tone, which leads.
    public static func effective(_ typed: String) -> String {
        let pieces = typed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !pieces.isEmpty else { return defaultLook }
        if let i = pieces.firstIndex(where: isTone) {
            var ordered = pieces
            let tone = ordered.remove(at: i)
            return ([tone] + ordered).joined(separator: ", ")
        }
        return ([defaultTone] + pieces).joined(separator: ", ")
    }

    /// The skin-tone piece of a look ("white man", "fair skin"), if it has one.
    public static func toneTag(_ look: String) -> String? {
        look.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first(where: isTone)
    }

    /// Negative terms against a man of a different skin tone. Only for a light tone (the case he hit).
    public static func negativeTerms(_ look: String) -> [String] {
        guard let tone = toneTag(look), tone.range(of: lightPattern, options: [.regularExpression, .caseInsensitive]) != nil else { return [] }
        return negativeDarkTerms
    }
    /// "dark-skinned male" is the illustrated models' tag; "black man" is the plain words photo models read.
    static let negativeDarkTerms = ["dark-skinned male", "black man"]

    static func isTone(_ piece: String) -> Bool {
        piece.range(of: tonePattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

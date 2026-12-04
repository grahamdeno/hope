import Foundation

/// The persona as Graham describes it during setup. Every value is typed on the phone;
/// nothing here has a default beyond empty text.
public struct PersonaProfile: Sendable, Equatable, Codable {
    public var herName: String
    public var personality: String
    public var howSheTalks: String
    public var sharedHistory: String
    public var inJokes: String
    public var hisLikes: String
    public var hisLimits: String
    public var explicitness: String
    /// Her fixed appearance, used for every image.
    public var appearance: String
    /// What she is to him ("wife", "girlfriend"...), typed on the phone. Empty means "wife", the
    /// wording from before this field existed.
    public var relationship: String

    public init(
        herName: String = "",
        personality: String = "",
        howSheTalks: String = "",
        sharedHistory: String = "",
        inJokes: String = "",
        hisLikes: String = "",
        hisLimits: String = "",
        explicitness: String = "",
        appearance: String = "",
        relationship: String = ""
    ) {
        self.herName = herName
        self.personality = personality
        self.howSheTalks = howSheTalks
        self.sharedHistory = sharedHistory
        self.inJokes = inJokes
        self.hisLikes = hisLikes
        self.hisLimits = hisLimits
        self.explicitness = explicitness
        self.appearance = appearance
        self.relationship = relationship
    }

    enum CodingKeys: String, CodingKey {
        case herName, personality, howSheTalks, sharedHistory, inJokes, hisLikes, hisLimits, explicitness, appearance, relationship
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) -> String { (try? c.decodeIfPresent(String.self, forKey: key)) ?? "" }
        self.init(
            herName: value(.herName), personality: value(.personality), howSheTalks: value(.howSheTalks),
            sharedHistory: value(.sharedHistory), inJokes: value(.inJokes), hisLikes: value(.hisLikes),
            hisLimits: value(.hisLimits), explicitness: value(.explicitness), appearance: value(.appearance),
            relationship: value(.relationship)
        )
    }

    public enum Field: String, CaseIterable, Sendable, Codable {
        case herName, personality, howSheTalks, sharedHistory, inJokes, hisLikes, hisLimits, explicitness, appearance, relationship
    }

    /// The word the system prompt uses for her role: his entry, or "wife" when he left it empty.
    public var relationshipWord: String {
        let word = relationship.trimmingCharacters(in: .whitespacesAndNewlines)
        return word.isEmpty ? "wife" : word
    }

    public subscript(field: Field) -> String {
        get {
            switch field {
            case .herName: herName
            case .personality: personality
            case .howSheTalks: howSheTalks
            case .sharedHistory: sharedHistory
            case .inJokes: inJokes
            case .hisLikes: hisLikes
            case .hisLimits: hisLimits
            case .explicitness: explicitness
            case .appearance: appearance
            case .relationship: relationship
            }
        }
        set {
            switch field {
            case .herName: herName = newValue
            case .personality: personality = newValue
            case .howSheTalks: howSheTalks = newValue
            case .sharedHistory: sharedHistory = newValue
            case .inJokes: inJokes = newValue
            case .hisLikes: hisLikes = newValue
            case .hisLimits: hisLimits = newValue
            case .explicitness: explicitness = newValue
            case .appearance: appearance = newValue
            case .relationship: relationship = newValue
            }
        }
    }
}

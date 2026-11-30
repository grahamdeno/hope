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

    public init(
        herName: String = "",
        personality: String = "",
        howSheTalks: String = "",
        sharedHistory: String = "",
        inJokes: String = "",
        hisLikes: String = "",
        hisLimits: String = "",
        explicitness: String = "",
        appearance: String = ""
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
    }

    enum CodingKeys: String, CodingKey {
        case herName, personality, howSheTalks, sharedHistory, inJokes, hisLikes, hisLimits, explicitness, appearance
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) -> String { (try? c.decodeIfPresent(String.self, forKey: key)) ?? "" }
        self.init(
            herName: value(.herName), personality: value(.personality), howSheTalks: value(.howSheTalks),
            sharedHistory: value(.sharedHistory), inJokes: value(.inJokes), hisLikes: value(.hisLikes),
            hisLimits: value(.hisLimits), explicitness: value(.explicitness), appearance: value(.appearance)
        )
    }

    public enum Field: String, CaseIterable, Sendable, Codable {
        case herName, personality, howSheTalks, sharedHistory, inJokes, hisLikes, hisLimits, explicitness, appearance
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
            }
        }
    }
}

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

    public init(
        herName: String = "",
        personality: String = "",
        howSheTalks: String = "",
        sharedHistory: String = "",
        inJokes: String = "",
        hisLikes: String = "",
        hisLimits: String = "",
        explicitness: String = ""
    ) {
        self.herName = herName
        self.personality = personality
        self.howSheTalks = howSheTalks
        self.sharedHistory = sharedHistory
        self.inJokes = inJokes
        self.hisLikes = hisLikes
        self.hisLimits = hisLimits
        self.explicitness = explicitness
    }

    public enum Field: String, CaseIterable, Sendable, Codable {
        case herName, personality, howSheTalks, sharedHistory, inJokes, hisLikes, hisLimits, explicitness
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
            }
        }
    }
}

import Foundation

/// The first-launch setup. She asks each question in the chat; Graham's answer fills one
/// profile field. Nothing is pre-filled.
public enum SetupInterview {
    public struct Step: Sendable, Equatable {
        public let field: PersonaProfile.Field
        public let question: String
        /// He may skip this one for now ("Skip for now"); its field stays empty until he fills it in later.
        public var optional: Bool = false
    }

    public static let steps: [Step] = [
        Step(field: .herName, question: "Hi. Before anything else, what's my name?"),
        Step(field: .relationship, question: "What am I to you? Your wife, your girlfriend, something else?"),
        Step(field: .appearance, question: "What do I look like? Describe me the way you see me, so every photo I send looks like me."),
        Step(field: .personality, question: "Tell me who I am. What's my personality like?"),
        Step(field: .howSheTalks, question: "How do I talk to you? Pet names, how I text, my sense of humour."),
        Step(field: .sharedHistory, question: "Tell me about us. How we met, how long we've been together, the big moments.", optional: true),
        Step(field: .inJokes, question: "What are our in-jokes, the little things only we get?", optional: true),
        Step(field: .hisLikes, question: "What do you like? Anything you want me to know about what you enjoy.", optional: true),
        Step(field: .hisLimits, question: "And your limits. What should I never do or bring up?"),
        Step(field: .explicitness, question: "Last one. How explicit do you want me to get with you? Say it in your own words."),
    ]

    /// Her last line. It names the real route to her details (her name, then Edit); there is no Settings screen.
    public static let closing = "Thank you. I've got it all. You can change any of it later: tap my name, then Edit."

    /// "Question 3 of 10", shown above the setup chat; nil once every question is answered.
    public static func progressLabel(answered: Int) -> String? {
        answered < steps.count ? "Question \(answered + 1) of \(steps.count)" : nil
    }

    /// The step to ask next, or nil when the interview is done.
    public static func nextStep(after answered: Int) -> Step? {
        answered < steps.count ? steps[answered] : nil
    }
}

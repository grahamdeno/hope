import Foundation
import NaturalLanguage
import Observation
import HopeCore

/// Talk mode on the phone (rules in HopeCore `TalkMode`): one yes/no vote per message he sends, from
/// word cues plus Apple's on-device sentence embedding (the vector the chat already stores for recall),
/// so no model is loaded or downloaded for it. His choice (Auto, Passionate, Thoughtful) comes from the
/// chat's + panel. Everything stays in UserDefaults; no chat text is logged.
@MainActor
@Observable
final class TalkModeCenter {
    static let shared = TalkModeCenter()

    private enum Key {
        static let choice = "talkMode.choice"
        static let state = "talkMode.state"
        static let heldSince = "talkMode.thoughtfulSince"
    }

    private let defaults = UserDefaults.standard

    var choice: TalkMode.Choice {
        didSet {
            defaults.set(choice.rawValue, forKey: Key.choice)
            EngineLog.add("talk mode set to \(choice.title)")
            // The hard switch (his request): a thoughtful session starts when he turns it on. Only what's
            // said from then on goes to Claude.
            if choice == .thoughtful, oldValue != .thoughtful {
                thoughtfulSince = Date()
            } else if choice != .thoughtful {
                thoughtfulSince = nil
            }
        }
    }

    /// When he turned the hard switch on; nil while it's off.
    private(set) var thoughtfulSince: Date? = nil {
        didSet { defaults.set(thoughtfulSince, forKey: Key.heldSince) }
    }

    /// The hard switch: thoughtful held by him.
    var hardThoughtful: Bool { choice == .thoughtful }

    /// One tap in the chat: on starts a thoughtful session, off goes back to Auto.
    func toggleHardThoughtful() {
        choice = hardThoughtful ? .auto : .thoughtful
    }

    private(set) var state: TalkMode.State {
        didSet {
            if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: Key.state) }
        }
    }

    /// The register her next reply uses.
    var mode: TalkMode.Mode { TalkMode.effective(choice: choice, state: state) }

    /// How far into the register her next reply is (his held choice is always all the way).
    var blend: Double { choice == .auto ? TalkMode.blend(repliesSinceChange: state.repliesSinceChange) : 1 }

    private init() {
        // Every stored property is set from locals first (Swift needs them all before reading any).
        let store = UserDefaults.standard
        let savedChoice = store.string(forKey: Key.choice).flatMap(TalkMode.Choice.init(rawValue:)) ?? .auto
        var since = store.object(forKey: Key.heldSince) as? Date
        // Held on thoughtful from an earlier build, before sessions had a start: the session starts now.
        if savedChoice == .thoughtful, since == nil {
            since = Date()
            store.set(since, forKey: Key.heldSince)
        }
        choice = savedChoice
        thoughtfulSince = since
        state = store.data(forKey: Key.state).flatMap { try? JSONDecoder().decode(TalkMode.State.self, from: $0) }
            ?? TalkMode.State()
    }

    /// The + panel row's second line.
    var subtitle: String {
        switch choice {
        case .auto: "Auto: \(mode == .thoughtful ? "thoughtful right now" : "passionate right now")"
        case .passionate: "Held on passionate"
        case .thoughtful: "Held on thoughtful"
        }
    }

    // MARK: The vote

    /// One of his messages: vote and count it. `vector` is the message's stored sentence embedding.
    func observe(_ text: String, vector: [Float]?) {
        let intimate = ChildrenGuard.intimateContext(recentTurns: [text], window: 1)
        let lean = vector.flatMap { self.lean(for: $0) }
        let vote = TalkMode.vote(text, intimate: intimate, lean: lean)
        var next = state
        let changed = next.apply(vote)
        state = next
        let leanText = lean.map { String(format: "%.3f", $0) } ?? "none"
        EngineLog.add("talk mode vote \(vote.mode?.rawValue ?? "unsure")\(vote.strong ? " (strong)" : ""), lean \(leanText)"
            + (changed ? ", now \(state.mode.rawValue)" : ""))
    }

    /// She finished a reply.
    func replied() {
        var next = state
        next.replied()
        state = next
    }

    // MARK: What her next reply uses

    func temperature(base: Double) -> Double {
        TalkMode.temperature(base: base, mode: mode, blend: blend)
    }

    var replyTokens: Int { TalkMode.replyTokens(mode: mode, blend: blend) }

    var noteLine: String? { TalkMode.noteLine(mode: mode, blend: blend) }

    // MARK: Examples for the embedding

    /// Neutral examples of each register. The vote compares his message with the average of each set.
    private static let thinkingExamples = [
        "What do you think gives a life meaning?",
        "Is it possible to be truly free if everything has a cause?",
        "I've been reading philosophy and I want to argue about it with you.",
        "Do you think morality is something we invent or something we discover?",
        "Why do people fear death so much, and should they?",
        "What would a good life look like if nobody was watching?",
        "I disagree with that idea, and here is why.",
        "Can a person change who they fundamentally are?",
        "What is the difference between happiness and meaning?",
        "Let's think through this question carefully together.",
    ]

    private static let closeExamples = [
        "I missed you so much today.",
        "Come here and kiss me.",
        "I can't stop thinking about you.",
        "You look so good tonight.",
        "I want you right next to me.",
        "How was your day, love?",
        "Lie down with me for a while.",
        "I love the way you tease me.",
        "Tell me what you want tonight.",
        "Good morning, beautiful.",
    ]

    private var centroids: (thinking: [Float], close: [Float])?
    private var centroidsTried = false

    private func lean(for vector: [Float]) -> Float? {
        if !centroidsTried {
            centroidsTried = true
            centroids = Self.makeCentroids()
        }
        guard let centroids, centroids.thinking.count == vector.count else { return nil }
        return Retrieval.cosine(vector, centroids.thinking) - Retrieval.cosine(vector, centroids.close)
    }

    private static func makeCentroids() -> (thinking: [Float], close: [Float])? {
        guard let embedder = NLEmbedding.sentenceEmbedding(for: .english) else { return nil }
        func average(_ lines: [String]) -> [Float]? {
            let vectors = lines.compactMap { embedder.vector(for: $0)?.map(Float.init) }
            guard let first = vectors.first else { return nil }
            var sum = [Float](repeating: 0, count: first.count)
            for vector in vectors where vector.count == sum.count {
                for i in sum.indices { sum[i] += vector[i] }
            }
            return sum.map { $0 / Float(vectors.count) }
        }
        guard let thinking = average(thinkingExamples), let close = average(closeExamples) else { return nil }
        return (thinking, close)
    }
}

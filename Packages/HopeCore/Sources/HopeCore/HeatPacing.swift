import Foundation

/// Heat-aware pacing for pictures drawn while he is using Hope.
///
/// A picture is the heaviest work Hope does. Starting one on a phone that is already hot makes it
/// hotter, and iOS slows the Neural Engine down anyway. So a picture waits while iOS reports the
/// phone as seriously hot or worse, and starts once it is back to fair or cooler. It waits at most
/// `maxWait`, then starts anyway, so a picture is never stuck. Night mode keeps its own pause rules.
public enum HeatPacing {
    /// The longest a picture waits for the phone to cool.
    public static let maxWait: TimeInterval = 20 * 60
    /// How often the heat is checked while waiting.
    public static let checkEvery: TimeInterval = 10

    /// Whether a picture should wait before it loads the photo model.
    public static func shouldWait(_ heat: ModelUpdates.Heat) -> Bool {
        heat >= .serious
    }

    /// Whether to keep waiting after `waited` seconds at `heat`.
    public static func keepWaiting(_ heat: ModelUpdates.Heat, waited: TimeInterval) -> Bool {
        shouldWait(heat) && waited < maxWait
    }
}

/// Heat backoff for plain chat (his report: "the phone gets really hot during just chat").
///
/// Her chat model runs on the GPU, the draft model beside it doubles the models at work, and a long
/// reply keeps both busy for a minute. As iOS reports the phone hotter, a reply does less: no draft
/// model and a short pause between tokens at serious, a shorter reply cap too, and at critical the reply
/// waits (at most `maxCoolWait`) for the phone to drop back before it starts. Her voice and her own
/// idle writing already stop at serious (`HerVoice.autoRead`, `callPrepTick`).
/// His request (build after 109): pacing starts as soon as the phone is warm (fair), with short GPU
/// rests every chunk of tokens, re-read before each chunk like `StoryHeat`. A cool phone (nominal)
/// still answers at full speed. Her replies show whole, so the rests are never seen as stutter.
public enum ChatHeat {
    public struct Plan: Equatable, Sendable {
        /// Whether the draft model may speed this reply up (it is a second model working beside hers).
        public var useDraft: Bool
        /// Seconds of rest between tokens, so the GPU isn't held flat out for the whole reply.
        public var tokenPause: TimeInterval
        /// The most tokens a chat reply may have, or nil for the usual limit.
        public var replyCap: Int?
        /// Whether the reply waits for the phone to cool before it starts.
        public var waitFirst: Bool
        /// Tokens written between longer GPU rests, or nil for no rests.
        public var chunkTokens: Int? = nil
        /// Seconds of rest after each chunk.
        public var chunkRest: TimeInterval = 0
    }

    /// The longest a reply waits for a critically hot phone, then it goes ahead (paced).
    public static let maxCoolWait: TimeInterval = 3 * 60
    /// How often the heat is checked while waiting.
    public static let checkEvery: TimeInterval = 5

    public static func plan(_ heat: ModelUpdates.Heat) -> Plan {
        switch heat {
        case .nominal: Plan(useDraft: true, tokenPause: 0, replyCap: nil, waitFirst: false)
        case .fair: Plan(useDraft: true, tokenPause: 0.015, replyCap: nil, waitFirst: false, chunkTokens: 120, chunkRest: 1.5)
        case .serious: Plan(useDraft: false, tokenPause: 0.03, replyCap: 260, waitFirst: false, chunkTokens: 80, chunkRest: 3)
        case .critical: Plan(useDraft: false, tokenPause: 0.06, replyCap: 180, waitFirst: true, chunkTokens: 60, chunkRest: 6)
        }
    }

    /// Whether a rest is due after `produced` tokens (a chunk just finished).
    public static func restDue(produced: Int, lastRestAt: Int, plan: Plan) -> Bool {
        guard let chunk = plan.chunkTokens else { return false }
        return produced - lastRestAt >= chunk
    }

    /// Whether to keep waiting after `waited` seconds at `heat`.
    public static func keepWaiting(_ heat: ModelUpdates.Heat, waited: TimeInterval) -> Bool {
        plan(heat).waitFirst && waited < maxCoolWait
    }

    /// The reply limit for this heat: the usual one, or the hot cap when it is lower.
    public static func replyTokens(_ usual: Int, heat: ModelUpdates.Heat) -> Int {
        min(usual, plan(heat).replyCap ?? usual)
    }
}

/// When her own idle work (a message or photo she sends first) may be prepared while Hope sits open.
///
/// His report: Hope open, nothing being made or read, and the phone hot. Idle prep ran her chat model,
/// then the photo model and the vision check, every time he paused for two minutes, and threw the
/// result away to start again whenever the chat moved on. Now: never unless the phone is cool
/// (nominal); a photo only on the charger; a text on the charger, or off it only in the last
/// `textLeadOffCharger` before it is due, so it isn't written again and again.
public enum IdlePrep {
    public enum Kind: Sendable { case text, photo }

    /// Off the charger, a text is written only this close to when it is due.
    public static let textLeadOffCharger: TimeInterval = 45 * 60

    public static func allowed(_ kind: Kind, heat: ModelUpdates.Heat, charging: Bool, dueIn: TimeInterval) -> Bool {
        guard heat == .nominal, dueIn > 0 else { return false }
        switch kind {
        case .photo: return charging
        case .text: return charging || dueIn <= textLeadOffCharger
        }
    }
}

/// Story writing runs the chat model for many minutes, so it is paced the whole way, not only once
/// the phone is hot: a short rest between tokens (a cap on tokens per second) and a longer GPU rest
/// after every chunk, both by the phone's heat right now. Read again before every chunk, so it
/// eases off as the phone warms and speeds up as it cools. The length of the story never changes.
public enum StoryHeat {
    public struct Plan: Equatable, Sendable {
        /// Whether the draft model may help (it is a second model working beside hers).
        public var useDraft: Bool
        /// Seconds of rest after each step.
        public var tokenPause: TimeInterval
        /// Tokens written between longer rests.
        public var chunkTokens: Int
        /// Seconds of rest after each chunk.
        public var chunkRest: TimeInterval
    }

    public static func plan(_ heat: ModelUpdates.Heat) -> Plan {
        switch heat {
        case .nominal: Plan(useDraft: true, tokenPause: 0, chunkTokens: 200, chunkRest: 1.5)
        case .fair: Plan(useDraft: true, tokenPause: 0.02, chunkTokens: 150, chunkRest: 3)
        case .serious: Plan(useDraft: false, tokenPause: 0.06, chunkTokens: 100, chunkRest: 6)
        case .critical: Plan(useDraft: false, tokenPause: 0.1, chunkTokens: 60, chunkRest: 12)
        }
    }

    /// Whether a rest is due after `produced` tokens (a chunk just finished).
    public static func restDue(produced: Int, lastRestAt: Int, plan: Plan) -> Bool {
        produced - lastRestAt >= plan.chunkTokens
    }
}

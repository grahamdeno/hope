import Foundation

/// What she is waiting on before her first words appear. The chat shows the same three dots for every
/// one of these, so a long wait looked like a hang; this names the stage and says how long it has been
/// (build 32: "typing dots for 3 minutes").
public enum ChatStage: Equatable, Sendable {
    /// Just started (his message was sent, nothing has run yet).
    case starting
    /// Her own background writing or memory upkeep is letting go of the models.
    case finishingOtherWork
    /// Hope is preparing a model on its own ("the picture model"), and that can't be interrupted.
    case preparing(String)
    /// The picture engine is finishing a picture or a model load.
    case waitingForPicture(letGo: Bool)
    /// The chat model file is being loaded into memory.
    case loadingModel
    /// The model is reading the whole conversation (the first reply after opening Hope starts cold).
    case reading
    /// iOS reports the phone as critically hot: her reply waits a little for it to cool (`ChatHeat`).
    case coolingDown
    /// A thoughtful reply is being written by Claude (talk mode's deeper thinking, `ThinkingCloud`).
    case thinkingDeeper
}

public enum ChatWait {
    /// Nothing is said for the first few seconds, so a quick reply never flashes a status.
    public static let showAfter: TimeInterval = 4
    /// The longest the cold read may go with no progress at all before it is stopped with Retry.
    public static let readStallLimit: TimeInterval = 240

    public static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// The line shown under the typing dots, or nil while it is still quick.
    public static func line(_ stage: ChatStage, elapsed: TimeInterval, readDone: Int? = nil, readTotal: Int? = nil) -> String? {
        guard elapsed >= showAfter else { return nil }
        let clock = clock(elapsed)
        switch stage {
        case .starting:
            return "Getting started… \(clock)"
        case .finishingOtherWork:
            return "Finishing something she was doing on her own… \(clock)"
        case .preparing(let what):
            return "Hope is getting \(what) ready first (a one-time step after an update). She answers when it's done, so keep Hope open. \(clock)"
        case .waitingForPicture(let letGo):
            return letGo ? "Waiting for the picture model to let go of a stopped picture… \(clock)"
                         : "Waiting for the picture model to finish an earlier picture… \(clock)"
        case .loadingModel:
            return "Loading her model… \(clock)"
        case .coolingDown:
            return "The phone is very hot. She'll answer as soon as it cools a little… \(clock)"
        case .thinkingDeeper:
            return "Thinking it through… \(clock)"
        case .reading:
            var text = "Reading the conversation… "
            if let done = readDone, let total = readTotal, total > 0 {
                text += "\(done.formatted()) of \(total.formatted()) · "
            }
            text += clock
            if elapsed >= 20 { text += ". The first reply after opening Hope reads the whole chat, so it takes longest." }
            return text
        }
    }

    /// The wait card's words (design review R1): what is happening, how long it has been, and what he can
    /// do meanwhile. One shape for every wait, in her voice, with no model or engine names.
    public struct Card: Equatable, Sendable {
        public var title: String
        public var detail: String
        public var hint: String?
    }

    /// The card shown in place of the typing dots, or nil while it is still quick.
    /// `totalElapsed` is the whole wait since he was first kept waiting, so the clock doesn't go back to
    /// 0:00 when waking turns into reading (design review 2, N3). `typicalLoad` is how long her wake-up
    /// usually takes on this phone (`LoadHistory`), when known.
    public static func card(_ stage: ChatStage, elapsed: TimeInterval, readDone: Int? = nil, readTotal: Int? = nil,
                            totalElapsed: TimeInterval? = nil, typicalLoad: TimeInterval? = nil) -> Card? {
        guard elapsed >= showAfter else { return nil }
        let clock = clock(max(elapsed, totalElapsed ?? 0))
        switch stage {
        case .starting:
            return Card(title: "Getting started", detail: clock, hint: nil)
        case .finishingOtherWork:
            return Card(title: "Finishing something she was doing", detail: clock, hint: nil)
        case .preparing(let what):
            return Card(title: "Getting \(what) ready", detail: "Once after an update · \(clock)",
                        hint: "Keep Hope open. She answers when it's done.")
        case .waitingForPicture(let letGo):
            return Card(title: letGo ? "Putting away the last photo first" : "Finishing an earlier photo first",
                        detail: clock, hint: nil)
        case .loadingModel:
            return Card(title: "Waking her up", detail: LoadHistory.line(typical: typicalLoad, elapsed: elapsed) + " · \(clock)",
                        hint: "You can keep typing. She answers when she's awake.")
        case .coolingDown:
            return Card(title: "Letting the phone cool down", detail: clock,
                        hint: "She answers as soon as it cools a little.")
        case .thinkingDeeper:
            return Card(title: "Thinking it through", detail: clock, hint: nil)
        case .reading:
            var detail = clock
            if let done = readDone, let total = readTotal, total > 0 {
                detail = "\(done.formatted()) of \(total.formatted()) · \(clock)"
            }
            return Card(title: "Reading the conversation", detail: detail,
                        hint: elapsed >= 20 ? "The first reply after opening Hope reads the whole chat, so it takes longest." : nil)
        }
    }

    /// How long a stage may take before it is called stuck. Nil when it can't be interrupted or has
    /// its own progress check (loading a model file, the cold read).
    public static func limit(_ stage: ChatStage) -> TimeInterval? {
        switch stage {
        case .starting, .loadingModel, .reading, .coolingDown, .thinkingDeeper: nil
        case .finishingOtherWork: 170
        case .preparing: 900
        case .waitingForPicture(let letGo): letGo ? 900 : 180
        }
    }

    /// The error shown when a stage ran past its limit.
    public static func stalledMessage(_ stage: ChatStage) -> String {
        switch stage {
        case .finishingOtherWork:
            return "She was still finishing something else after about 3 minutes. Tap Retry."
        case .preparing(let what):
            return "Hope was still getting \(what) ready after 15 minutes. Turn off \"Download and prepare new models\" in Settings > Model, then reopen Hope."
        case .waitingForPicture:
            return "The picture model is still busy. Close Hope (swipe it away), open it again and give it a moment before you write."
        case .reading:
            return "She stopped making progress reading the conversation. Tap Retry."
        case .starting, .loadingModel, .coolingDown, .thinkingDeeper:
            return "She didn't start answering. Tap Retry."
        }
    }

    /// True once `since` has gone `limit` seconds with no change.
    public static func stalled(_ stage: ChatStage, elapsed: TimeInterval) -> Bool {
        guard let limit = limit(stage) else { return false }
        return elapsed > limit
    }
}

/// Progress of the model reading a prompt, readable from the main actor without waiting on the engine
/// (the engine is busy doing the reading). Lock-protected.
public final class PrefillProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var done = 0
    private var total = 0
    private var changed = Date()

    public init() {}

    public struct Snapshot: Equatable, Sendable {
        public var done: Int
        public var total: Int
        public var changed: Date
    }

    public func begin(total: Int, done: Int) {
        lock.withLock { self.total = total; self.done = done; changed = Date() }
    }

    public func advance(to done: Int) {
        lock.withLock { self.done = done; changed = Date() }
    }

    public func clear() {
        lock.withLock { done = 0; total = 0; changed = Date() }
    }

    /// Nil when nothing is being read.
    public func snapshot() -> Snapshot? {
        lock.withLock { total > 0 ? Snapshot(done: done, total: total, changed: changed) : nil }
    }
}

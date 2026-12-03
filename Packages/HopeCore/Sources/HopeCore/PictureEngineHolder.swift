import Foundation

/// Who has the picture model right now, and what a picture waiting for it says (build 33).
///
/// The image engine runs one call at a time, and a model load or the decode after the last step
/// can't be interrupted. A picture that has to wait names what it waits on, a Retry of the same photo
/// says it is waiting on its own last try (and is not started a second time while that try is live),
/// and a holder whose task is gone (stopped, replaced or released) is shown as letting go.
public struct PictureEngineHolder: Equatable, Sendable {
    /// The job or chat message the call works for. Nil for work with no job (warmup, her own photos).
    public var owner: UUID?
    /// What it is, in words: "a chat photo", "warming up the photo model".
    public var label: String
    public var since: Date
    /// Its task was stopped, replaced or released; the engine lets go as soon as the call returns.
    public var abandoned: Bool

    public init(owner: UUID?, label: String, since: Date = Date(), abandoned: Bool = false) {
        self.owner = owner
        self.label = label
        self.since = since
        self.abandoned = abandoned
    }
}

public enum PictureEngineWait {
    public enum Kind: Equatable, Sendable {
        /// Nothing holds the engine.
        case free
        /// This photo's own earlier try still has the engine (a Retry).
        case ownLastTry
        /// Another live job has it.
        case other(String)
        /// Something whose task is gone still has it (it can't be interrupted part-way).
        case lettingGo(String)
    }

    /// What a picture for `me` is waiting on. `live` is every owner that still has a running task.
    public static func kind(holder: PictureEngineHolder?, me: UUID?, live: Set<UUID>) -> Kind {
        guard let holder else { return .free }
        if let me, holder.owner == me { return .ownLastTry }
        if holder.abandoned { return .lettingGo(holder.label) }
        if let owner = holder.owner, !live.contains(owner) { return .lettingGo(holder.label) }
        return .other(holder.label)
    }

    /// The words after "Waiting for …" (PictureProgress.waiting).
    public static func what(_ kind: Kind) -> String? {
        switch kind {
        case .free: nil
        case .ownLastTry: "this photo's last try to let go of the picture model (a load or finish can't be stopped part-way)"
        case .other(let label): "the picture model to finish \(label)"
        case .lettingGo(let label): "the picture model to let go of \(label) that was stopped"
        }
    }

    /// Whether Retry on `id` should leave the attempt still running alone instead of starting again:
    /// it is live and in a step that can't be interrupted, so a new try would only wait on it.
    public static func retryKeepsRunningAttempt(holder: PictureEngineHolder?, retrying id: UUID, slotHolder: UUID?) -> Bool {
        guard let holder, slotHolder == id, holder.owner == id, !holder.abandoned else { return false }
        return true
    }

    /// Release picture model: what to tell him once everything was asked to stop.
    public static func releaseMessage(holder: PictureEngineHolder?, now: Date = Date()) -> String {
        guard let holder else { return "The picture model is free. Tap Try again on the photo." }
        let seconds = max(0, Int(now.timeIntervalSince(holder.since)))
        let clock = String(format: "%d:%02d", seconds / 60, seconds % 60)
        return "The picture model is still inside \(holder.label) (\(clock)). It can't be stopped part-way through a load or finish; it lets go when that ends. If it doesn't within a few minutes, close Hope (swipe it away) and open it again."
    }
}

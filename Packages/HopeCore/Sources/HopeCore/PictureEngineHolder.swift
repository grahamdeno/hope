import Foundation

/// Who has the picture model right now, and what a picture waiting for it says (build 33).
///
/// The image engine runs one call at a time, and a model load or the decode after the last step
/// can't be interrupted. A picture that has to wait names what it waits on. The picture he is
/// making does not wait on its own call, and Clear stuck jobs, Release picture model and Retry
/// leave that call alone instead of marking it "letting go" and starting another try that only waits.
public struct PictureEngineHolder: Equatable, Sendable {
    /// The job or chat message the call works for. Nil for work with no job (warmup, her own photos).
    public var owner: UUID?
    /// What it is, in words: "a chat photo", "warming up the photo model".
    public var label: String
    public var since: Date
    /// Its task was stopped, replaced or released; the engine lets go as soon as the call returns.
    public var abandoned: Bool
    /// Which try of that photo made the call (the chat's render slot generation). A retry has the
    /// same `owner` as the try it replaced, so this is what tells "your new try" from "the old load".
    public var attempt: Int?

    public init(owner: UUID?, label: String, since: Date = Date(), abandoned: Bool = false, attempt: Int? = nil) {
        self.owner = owner
        self.label = label
        self.since = since
        self.abandoned = abandoned
        self.attempt = attempt
    }

    /// True when this call is an earlier try of `photo` than `attempt`: same photo, a different
    /// (older) try. Without attempts on both sides it can't be told, so it is not.
    public func isEarlierTry(of photo: UUID?, attempt current: Int?) -> Bool {
        guard let photo, owner == photo, let mine = attempt, let current else { return false }
        return mine != current
    }
}

public enum PictureEngineWait {
    public enum Kind: Equatable, Sendable {
        /// Nothing holds the engine.
        case free
        /// This photo already has the engine (its current try, or a call of its own that was
        /// marked abandoned). Not a wait, and not the stuck letting-go notice.
        case ownWork
        /// Another live job has it.
        case other(String)
        /// Something else, whose task is gone, still has it (it can't be interrupted part-way).
        case lettingGo(String)
        /// An earlier try of this same photo is still inside a model load that can't be stopped.
        /// The new try waits for it, visibly, and then draws with what that load left in memory.
        case ownEarlierTry
    }

    /// What a picture for `me` is waiting on. `live` is every owner that still has a running task.
    ///
    /// This photo's own call is `ownWork` even when it was marked abandoned. Treating that as
    /// "letting go" made Retry show "Waiting for the picture model to let go of a chat photo that
    /// was stopped" for the photo he is making, and the new try only waited.
    public static func kind(holder: PictureEngineHolder?, me: UUID?, live: Set<UUID>) -> Kind {
        kind(holder: holder, me: me, attempt: nil, live: live)
    }

    /// With `attempt`, an earlier try of the same photo is `ownEarlierTry`: it waits (visibly)
    /// instead of slipping past the wait into the engine's lock, where it looked like a load
    /// that never moved and nothing in Jobs said why.
    public static func kind(holder: PictureEngineHolder?, me: UUID?, attempt: Int?, live: Set<UUID>) -> Kind {
        guard let holder else { return .free }
        if holder.isEarlierTry(of: me, attempt: attempt) { return .ownEarlierTry }
        if let me, holder.owner == me { return .ownWork }
        if holder.abandoned { return .lettingGo(holder.label) }
        if let owner = holder.owner, !live.contains(owner) { return .lettingGo(holder.label) }
        return .other(holder.label)
    }

    /// Whether a picture should sit and wait for this holder. Its own call is never a wait.
    public static func waits(_ kind: Kind) -> Bool {
        switch kind {
        case .free, .ownWork: false
        case .other, .lettingGo, .ownEarlierTry: true
        }
    }

    public static func waitsOnEngine(holder: PictureEngineHolder?, photo: UUID?) -> Bool {
        waits(kind(holder: holder, me: photo, live: []))
    }

    /// What Retry or the chat's refresh should do with the picture model.
    public enum Next: Equatable, Sendable {
        /// This photo's live try already has the slot. Leave it. Starting again would cancel it
        /// and then wait on the call that cancel could not interrupt.
        case leaveRunning
        /// Draw. `joinAbandoned` means some other stopped call still has the model: wait until
        /// that call returns, and don't put a job in the queue while waiting. This photo's own
        /// call is never joined that way.
        case draw(joinAbandoned: Bool)
    }

    /// The attempt in the slot is left alone. A stopped call that belongs to this same photo does
    /// not make the new try wait or show the letting-go notice.
    public static func next(holder: PictureEngineHolder?, retrying id: UUID, slotHolder: UUID?) -> Next {
        if retryKeepsRunningAttempt(holder: holder, retrying: id, slotHolder: slotHolder) {
            return .leaveRunning
        }
        let joinAbandoned = holder?.abandoned == true && holder?.owner != id
        return .draw(joinAbandoned: joinAbandoned)
    }

    /// The words after "Waiting for …" (PictureProgress.waiting). Nil when there is nothing to wait on.
    public static func what(_ kind: Kind) -> String? {
        switch kind {
        case .free, .ownWork: nil
        case .other(let label): "the picture model to finish \(label)"
        case .lettingGo(let label): "the picture model to let go of \(label) that was stopped"
        case .ownEarlierTry: "the model load from your last try to finish (a load can't be stopped part-way). This try draws right after it, without loading again"
        }
    }

    /// The stuck letting-go line Retry would show, or nil for the photo he is making.
    /// Nil means that line is not shown: "Waiting for the picture model to let go of a chat photo that was stopped".
    public static func retryLettingGoNotice(holder: PictureEngineHolder?, photo: UUID) -> String? {
        guard let holder, holder.abandoned, holder.owner != photo else { return nil }
        return what(.lettingGo(holder.label))
    }

    /// Whether Retry on `id` should leave the attempt still running instead of starting again.
    /// The slot holder is that attempt. Replacing it cancels the photo and the new try only waits.
    public static func retryKeepsRunningAttempt(holder _: PictureEngineHolder?, retrying id: UUID, slotHolder: UUID?) -> Bool {
        slotHolder == id
    }

    /// Clear stuck jobs and Release picture model cancel a job only when it is not the picture
    /// he is making right now.
    public static func releaseCancels(job: UUID, livePhoto: UUID?) -> Bool {
        guard let livePhoto else { return true }
        return job != livePhoto
    }

    /// Release picture model marks the engine call abandoned only when that call is not the
    /// picture he is making. Abandoning his picture stops it at the next step, which is a cancel.
    public static func releaseAbandons(holder: PictureEngineHolder?, livePhoto: UUID?) -> Bool {
        guard let holder else { return false }
        guard let livePhoto else { return true }
        return holder.owner != livePhoto
    }

    /// Release picture model unloads the model only when no picture he asked for is waiting to use it.
    /// A retry waiting on its earlier try's load draws with what that load leaves in memory;
    /// unloading it there threw the load away and the retry started the whole load again.
    public static func releaseUnloads(livePhoto: UUID?, engineBusy: Bool) -> Bool {
        livePhoto == nil && !engineBusy
    }

    /// He can ask for a different picture while this one is being made. It waits its turn.
    /// The one already running is not cancelled to make room, and it does not refuse the new one.
    public static func queuesBehind(livePhoto: UUID?, asking: UUID) -> Bool {
        guard let livePhoto else { return false }
        return livePhoto != asking
    }

    /// Release picture model: what to tell him.
    ///
    /// `sparedLivePhoto` means the picture he is making was left running. A Core ML load, and the
    /// step already inside the model, still can't be stopped part-way; the button does not cancel
    /// that picture to try.
    public static func releaseMessage(holder: PictureEngineHolder?, sparedLivePhoto: Bool = false, now: Date = Date()) -> String {
        if sparedLivePhoto {
            if let holder {
                let seconds = max(0, Int(now.timeIntervalSince(holder.since)))
                let clock = String(format: "%d:%02d", seconds / 60, seconds % 60)
                return "The picture you're making was left running. The picture model is inside \(holder.label) (\(clock)). A load or a finish can't be stopped part-way; it lets go when that picture is done."
            }
            return "The picture you're making was left running. A load or a finish can't be stopped part-way."
        }
        guard let holder else { return "The picture model is free. Tap Try again on the photo." }
        let seconds = max(0, Int(now.timeIntervalSince(holder.since)))
        let clock = String(format: "%d:%02d", seconds / 60, seconds % 60)
        return "The picture model is still inside \(holder.label) (\(clock)). It can't be stopped part-way through a load or finish; it lets go when that ends. If it doesn't within a few minutes, close Hope (swipe it away) and open it again."
    }
}

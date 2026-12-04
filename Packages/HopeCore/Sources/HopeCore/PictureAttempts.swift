import Foundation

/// Who owns the one chat picture slot (a photo or GIF being made in the chat), so a retry of the
/// same image replaces the old attempt instead of waiting on it, and an old attempt that finishes
/// late can never clear, fail or finish a newer attempt's state.
///
/// Every attempt gets a generation number from `acquire`. Whatever an attempt does when it ends
/// (clear the busy state, write a note on the photo, end its background job, finish its job on the
/// Jobs screen) is done only while `isCurrent(generation)` is true.
public struct RenderSlot: Equatable, Sendable {
    public private(set) var generation = 0
    /// The photo or GIF holding the slot now (nil when free).
    public private(set) var holder: UUID?

    public init() {}

    public var isHeld: Bool { holder != nil }

    /// A new attempt takes the slot, replacing whoever held it. Never waits.
    @discardableResult
    public mutating func acquire(_ key: UUID) -> Int {
        generation += 1
        holder = key
        return generation
    }

    /// True only for the attempt that holds the slot right now.
    public func isCurrent(_ attempt: Int) -> Bool { holder != nil && attempt == generation }

    /// The attempt ends normally. Does nothing (returns false) for an attempt that was replaced or
    /// released already.
    @discardableResult
    public mutating func release(_ attempt: Int) -> Bool {
        guard isCurrent(attempt) else { return false }
        holder = nil
        return true
    }

    /// Frees the slot at once, whatever the attempt holding it is still doing (stuck in a model load,
    /// waiting on something that never finishes). That attempt is stale from now on. Returns who held it.
    @discardableResult
    public mutating func forceRelease() -> UUID? {
        let was = holder
        holder = nil
        generation += 1
        return was
    }
}

/// An attempt number per job id, so a delayed "finish this job" from an old attempt is ignored when
/// the same job (same photo, tried again) has started over in the meantime.
public struct AttemptCounter: Equatable, Sendable {
    private var numbers: [UUID: Int] = [:]
    public init() {}

    @discardableResult
    public mutating func next(_ id: UUID) -> Int {
        let number = (numbers[id] ?? 0) + 1
        numbers[id] = number
        return number
    }

    public func current(_ id: UUID) -> Int? { numbers[id] }
    public func isCurrent(_ id: UUID, _ number: Int?) -> Bool { numbers[id] == number }
    public mutating func forget(_ id: UUID) { numbers[id] = nil }
}

/// Waiting for another task without ever waiting forever: the wait ends when that task ends, when the
/// limit passes, or when the waiting task is cancelled (which `await task.value` alone ignores).
public enum BoundedWait {
    public enum Outcome: Equatable, Sendable { case finished, timedOut }

    /// Returns `.finished` or `.timedOut`; throws `CancellationError` if the caller is cancelled.
    /// The other task is never cancelled or waited on past the limit.
    public static func wait(for task: Task<Void, Never>, limit: TimeInterval) async throws -> Outcome {
        let gate = Gate()
        // Ends by itself when the other task does; if that never happens it is a few bytes, not a held slot.
        Task { await task.value; gate.open(.success(.finished)) }
        let timer = Task {
            do {
                try await Task.sleep(for: .seconds(max(limit, 0)))
                gate.open(.success(.timedOut))
            } catch {}
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await gate.value()
        } onCancel: {
            gate.open(.failure(CancellationError()))
        }
    }

    /// A one-time result that can be set from anywhere and awaited once.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<Outcome, Error>?
        private var waiter: CheckedContinuation<Outcome, Error>?

        func open(_ outcome: Result<Outcome, Error>) {
            let waiting: CheckedContinuation<Outcome, Error>? = lock.withLock {
                guard result == nil else { return nil }
                result = outcome
                let w = waiter
                waiter = nil
                return w
            }
            waiting?.resume(with: outcome)
        }

        func value() async throws -> Outcome {
            try await withCheckedThrowingContinuation { continuation in
                let ready: Result<Outcome, Error>? = lock.withLock {
                    if let result { return result }
                    waiter = continuation
                    return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        }
    }
}

/// Why a picture job counts as stuck, and what it says (build 22). The phase and time limits are in
/// `PictureProgress`; this adds the wording for the Jobs screen and the photo's note.
public enum PictureStall {
    /// The note on the photo when the watchdog gave up on it.
    public static func note(reason: String, switchedModel: Bool, isGIF: Bool) -> String {
        if isGIF { return "The GIF stopped (\(reason)). Ask for it again." }
        return switchedModel
            ? "The photo stalled (\(reason)). Switched back to the photo model that worked; tap Try again."
            : "The photo stalled (\(reason)). Tap Try again."
    }

    /// Whether a stalled phase is only waiting on something else (so the photo model is not to blame).
    public static func blamesModel(_ phase: PictureProgress.Phase?) -> Bool {
        switch phase {
        // Waiting on something else, finishing (the decoder, often a shape pack's) or the vision
        // check: none of these means the photo model is broken, so the model is never switched (build 30).
        // The face detail pass runs after the picture was drawn, so it never blames the model either.
        // The face detail pass and the upscaler run after the picture was drawn, so they never blame the model either.
        case .some(.waiting), .some(.cooling), .some(.finishing), .some(.decoding), .some(.checking), .some(.detailing), .some(.sharpening): false
        default: true
        }
    }
}

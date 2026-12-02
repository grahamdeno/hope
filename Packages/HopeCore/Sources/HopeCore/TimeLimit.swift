import Foundation

/// Runs an async step with a time limit (build 30, image-hang fix). The vision check on a finished
/// picture uses it: when the check takes too long the picture is kept as drawn.
public enum TimeLimit {
    enum Outcome<T: Sendable>: Sendable {
        case finished(T?)
        case cutOff
    }

    /// The step's value, or nil when `limit` passes first. On timeout the step is cancelled and given
    /// up to `grace` seconds to wind down (so its model can leave memory) before this returns. It is
    /// never waited on past that. Cancelling the caller cancels the step and returns nil.
    public static func value<T: Sendable>(limit: TimeInterval, grace: TimeInterval = 0,
                                          _ operation: @escaping @Sendable () async -> T?) async -> T? {
        let first = OneValue<Outcome<T>>()
        let work = Task { first.set(.finished(await operation())) }
        let timer = Task {
            try? await Task.sleep(for: .seconds(max(limit, 0)))
            if !Task.isCancelled { first.set(.cutOff) }
        }
        let outcome = await withTaskCancellationHandler {
            await first.value()
        } onCancel: {
            first.set(.cutOff)
        }
        timer.cancel()
        switch outcome {
        case .finished(let value):
            return value
        case .cutOff:
            work.cancel()
            if grace > 0 {
                let ended = OneValue<Bool>()
                Task { await work.value; ended.set(true) }
                Task { try? await Task.sleep(for: .seconds(grace)); ended.set(false) }
                _ = await ended.value()
            }
            return nil
        }
    }

    /// A value set once (the first set wins) from anywhere, awaited once.
    final class OneValue<V: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: V?
        private var waiter: CheckedContinuation<V, Never>?

        func set(_ value: V) {
            let resume: CheckedContinuation<V, Never>? = lock.withLock {
                guard stored == nil else { return nil }
                stored = value
                let w = waiter
                waiter = nil
                return w
            }
            resume?.resume(returning: value)
        }

        func value() async -> V {
            await withCheckedContinuation { continuation in
                let ready: V? = lock.withLock {
                    if let stored { return stored }
                    waiter = continuation
                    return nil
                }
                if let ready { continuation.resume(returning: ready) }
            }
        }
    }
}

/// One at a time (build 30): the vision model is never loaded twice at once. Waiters go in order.
public actor SerialGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public var isBusy: Bool { busy }

    public func enter() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    public func leave() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    /// Runs `body` alone. A caller cancelled while it waited gives up its turn with CancellationError.
    public nonisolated func run<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        await enter()
        do {
            try Task.checkCancellation()
            let value = try await body()
            await leave()
            return value
        } catch {
            await leave()
            throw error
        }
    }
}

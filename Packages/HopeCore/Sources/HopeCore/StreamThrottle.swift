import Foundation

/// Batches streamed tokens so the chat screen redraws a few times a second instead of once per token.
/// Pure and clock-injected so it can be tested; the app wraps it in an actor.
public struct StreamThrottle: Sendable {
    /// About 15 redraws a second: smooth to the eye, cheap for SwiftUI.
    public static let defaultInterval: TimeInterval = 0.066

    public let interval: TimeInterval
    private var buffer = ""
    private var lastPublish: TimeInterval?

    public init(interval: TimeInterval = StreamThrottle.defaultInterval) {
        self.interval = interval
    }

    /// Adds a token. Returns the text to publish now, or nil to keep buffering.
    /// The first token is published at once so the reply starts without a lag.
    public mutating func add(_ token: String, at now: TimeInterval) -> String? {
        buffer += token
        if let last = lastPublish, now - last < interval { return nil }
        lastPublish = now
        return take()
    }

    /// Whatever is still buffered, for the end of the stream.
    public mutating func flush() -> String { take() }

    public var hasPending: Bool { !buffer.isEmpty }

    private mutating func take() -> String {
        defer { buffer = "" }
        return buffer
    }
}

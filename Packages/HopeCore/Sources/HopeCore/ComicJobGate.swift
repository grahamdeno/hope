import Foundation

/// Which comic job is running, and whether a new request (Write the missing pages, Draw) may
/// start. A job that was stopped (the background time ran out) or has shown no progress for
/// `stallAfter` seconds is stalled: a new request replaces it instead of being ignored. Each job
/// has its own token, so a stalled job that finishes late can't clear the one that replaced it.
public struct ComicJobGate: Sendable {
    public static let stallAfter: TimeInterval = 300

    public struct Entry: Sendable, Equatable {
        public var token: UUID
        public var lastActivity: Date
        public var stopped: Bool
    }

    public enum Decision: Equatable, Sendable { case start, replace, busy }

    public private(set) var entries: [UUID: Entry] = [:]

    public init() {}

    public func decide(_ id: UUID, now: Date = Date()) -> Decision {
        guard entries[id] != nil else { return .start }
        return isStalled(id, now: now) ? .replace : .busy
    }

    public func isStalled(_ id: UUID, now: Date = Date()) -> Bool {
        guard let entry = entries[id] else { return false }
        return entry.stopped || now.timeIntervalSince(entry.lastActivity) > Self.stallAfter
    }

    public func isActive(_ id: UUID) -> Bool { entries[id] != nil }

    @discardableResult
    public mutating func start(_ id: UUID, now: Date = Date()) -> UUID {
        let token = UUID()
        entries[id] = Entry(token: token, lastActivity: now, stopped: false)
        return token
    }

    /// Progress from the job now running.
    public mutating func touch(_ id: UUID, now: Date = Date()) {
        guard var entry = entries[id], !entry.stopped else { return }
        entry.lastActivity = now
        entries[id] = entry
    }

    /// The background time ran out: whatever it was waiting on, the job counts as stalled.
    public mutating func markStopped(_ id: UUID) {
        entries[id]?.stopped = true
    }

    /// The job with `token` ended. False (and nothing cleared) when it was already replaced.
    @discardableResult
    public mutating func finish(_ id: UUID, token: UUID) -> Bool {
        guard entries[id]?.token == token else { return false }
        entries[id] = nil
        return true
    }

    /// The app was suspended for `gap` seconds: that time isn't counted as no progress.
    public mutating func skip(_ gap: TimeInterval) {
        for id in entries.keys { entries[id]?.lastActivity.addTimeInterval(gap) }
    }
}

/// What a comic needs next, and what's missing for it.
public enum ComicNext {
    public enum Action: Equatable, Sendable { case write, draw, nothing }
    public enum Need: Equatable, Sendable { case chatModel, pictureModel }

    /// Missing pages are written first (writing draws afterwards); otherwise undrawn panels or the cover.
    public static func action(pages: [Comics.Page], coverDrawn: Bool) -> Action {
        if !Comics.unwrittenPages(pages).isEmpty { return .write }
        let undrawn = pages.contains { $0.panels.contains { $0.fileName == nil && !$0.scene.isEmpty } }
        return undrawn || (!coverDrawn && !pages.isEmpty) ? .draw : .nothing
    }

    /// Writing needs only the chat model (not the draft or the shape packs); drawing needs the picture model.
    public static func missing(for action: Action, chatReady: Bool, pictureReady: Bool) -> Need? {
        switch action {
        case .write: chatReady ? nil : .chatModel
        case .draw: pictureReady ? nil : .pictureModel
        case .nothing: nil
        }
    }

    public static func message(_ need: Need) -> String {
        switch need {
        case .chatModel: "Her chat model isn't on this phone, so she can't write the pages. Download it, then tap Write the missing pages again."
        case .pictureModel: "The pages are written, but the picture model isn't on this phone, so nothing can be drawn yet. Download it to draw them."
        }
    }
}

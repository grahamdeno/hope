import Foundation

/// Every queued or running job (his request, t138u): chat photos, captions, comics, GIFs, the
/// nightly comic and model downloads, with their order, pause state and a short history. Pure data,
/// saved across relaunches; the app's JobCenter runs it. Chat replies are not jobs: they always
/// come first.
public struct JobBoard: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case chatPhoto, chatGIF, caption, comic, nightly, gif, download, story
        public var label: String {
            switch self {
            case .chatPhoto: "Chat photo"
            case .chatGIF: "Chat GIF"
            case .caption: "Captioned photo"
            case .comic: "Comic"
            case .nightly: "Nightly comic"
            case .gif: "GIF"
            case .download: "Download"
            case .story: "Story"
            }
        }
        public var symbol: String {
            switch self {
            case .chatPhoto: "photo"
            case .chatGIF, .gif: "photo.stack"
            case .caption: "textformat"
            case .comic, .nightly: "book.pages"
            case .download: "arrow.down.circle"
            case .story: "text.book.closed"
            }
        }
    }

    public enum Status: String, Codable, Sendable {
        case queued, running, paused, done, failed, cancelled
        public var isFinished: Bool { self == .done || self == .failed || self == .cancelled }
        public var label: String {
            switch self {
            case .queued: "Waiting"
            case .running: "Running"
            case .paused: "Paused"
            case .done: "Finished"
            case .failed: "Failed"
            case .cancelled: "Cancelled"
            }
        }
    }

    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        public var kind: Kind
        public var title: String
        public var status: Status
        public var detail: String?
        public var progress: Double?
        public var createdAt: Date
        public var startedAt: Date?
        public var endedAt: Date?
        /// Why it failed or was cancelled.
        public var reason: String?
        /// Waiting for its turn at the models right now.
        public var waiting: Bool

        public init(id: UUID, kind: Kind, title: String, status: Status = .queued, createdAt: Date = Date()) {
            self.id = id
            self.kind = kind
            self.title = title
            self.status = status
            self.createdAt = createdAt
            self.waiting = false
        }
    }

    public static let historyLimit = 40

    /// Running first, then the waiting order he set.
    public private(set) var queue: [Entry] = []
    /// Newest first.
    public private(set) var history: [Entry] = []

    public init() {}

    public func entry(_ id: UUID) -> Entry? { queue.first { $0.id == id } }

    /// Chat capsule. Nil when nothing is queued, running or paused, which is when the Jobs screen
    /// says nothing is waiting or running. History is not counted. A running job is not called waiting.
    public var capsuleLine: String? {
        guard !queue.isEmpty else { return nil }
        let count = queue.count
        let word = count == 1 ? "job" : "jobs"
        let running = queue.reduce(0) { $0 + ($1.status == .running ? 1 : 0) }
        if running == count { return "\(count) \(word) running" }
        if running == 0 { return "\(count) \(word) waiting" }
        return "\(running) running · \(count - running) waiting"
    }

    /// Adds a job (or brings back one with the same id, keeping its place if it's already queued).
    public mutating func add(_ entry: Entry) {
        history.removeAll { $0.id == entry.id }
        if let index = queue.firstIndex(where: { $0.id == entry.id }) {
            let keep = queue[index]
            queue[index] = entry
            queue[index].createdAt = keep.createdAt
            if keep.status == .paused { queue[index].status = .paused }
        } else {
            queue.append(entry)
        }
        pin()
    }

    public mutating func update(_ id: UUID, detail: String? = nil, progress: Double? = nil) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        if let detail { queue[index].detail = detail }
        if let progress { queue[index].progress = min(max(progress.isFinite ? progress : 0, 0), 1) }
    }

    /// It has the models now: it goes to the top.
    public mutating func start(_ id: UUID, at date: Date = Date()) {
        guard let index = queue.firstIndex(where: { $0.id == id }), queue[index].status != .paused else { return }
        queue[index].status = .running
        queue[index].waiting = false
        if queue[index].startedAt == nil { queue[index].startedAt = date }
        pin()
    }

    /// Between steps, or set aside: back in the waiting order (it keeps its place).
    public mutating func yield(_ id: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == id }), queue[index].status == .running else { return }
        queue[index].status = .queued
    }

    public mutating func setWaiting(_ id: UUID, _ waiting: Bool) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        queue[index].waiting = waiting
    }

    public mutating func pause(_ id: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        queue[index].status = .paused
        queue[index].waiting = false
        pin()
    }

    public mutating func resume(_ id: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == id }), queue[index].status == .paused else { return }
        queue[index].status = .queued
    }

    /// Done, failed or cancelled: into the history, newest first.
    public mutating func finish(_ id: UUID, _ status: Status, reason: String? = nil, at date: Date = Date()) {
        guard status.isFinished, let index = queue.firstIndex(where: { $0.id == id }) else { return }
        var entry = queue.remove(at: index)
        entry.status = status
        entry.reason = reason
        entry.endedAt = date
        entry.waiting = false
        history.removeAll { $0.id == id }
        history.insert(entry, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
    }

    /// His new order (from dragging). The running job stays on top whatever the order says.
    public mutating func reorder(_ ids: [UUID]) {
        var ordered: [Entry] = ids.compactMap { id in queue.first { $0.id == id } }
        ordered += queue.filter { entry in !ids.contains(entry.id) }
        queue = ordered
        pin()
    }

    /// Whether this job may take the models now: nothing ahead of it in his order is waiting for
    /// them, and it isn't paused. (Jobs not on the board always may.)
    ///
    /// `live` (build 32): the ids of jobs that really have a task behind them in this run. An entry
    /// that isn't live (left over from before a relaunch, or whose task ended without clearing it)
    /// never holds anyone up. Nil counts every entry as live (the old behavior).
    public func mayGo(_ id: UUID?, live: Set<UUID>? = nil) -> Bool {
        guard let id, let mine = queue.firstIndex(where: { $0.id == id }) else { return true }
        if queue[mine].status == .paused { return false }
        return !queue[..<mine].contains { $0.waiting && $0.status != .paused && (live?.contains($0.id) ?? true) }
    }

    /// Clear stuck jobs (build 32): every waiting, running or paused entry goes to the history as
    /// cancelled, whatever state it is in. Returns the ids so their cancel actions can run.
    ///
    /// `keeping` is the picture he is making right now. That entry stays on the board and is not
    /// in the returned ids, so its cancel action does not run.
    @discardableResult
    public mutating func clearAll(keeping livePhoto: UUID? = nil, reason: String, at date: Date = Date()) -> [UUID] {
        let ids = queue.map(\.id).filter { id in
            guard let livePhoto else { return true }
            return id != livePhoto
        }
        for id in ids { finish(id, .cancelled, reason: reason, at: date) }
        return ids
    }

    /// Launch sweep (build 32): in a fresh process nothing is running, so any entry not in `live`
    /// is dropped to the history as failed (it shows Retry where that applies). Returns the ids.
    @discardableResult
    public mutating func sweep(keeping live: Set<UUID>, reason: String, at date: Date = Date()) -> [UUID] {
        let stale = queue.map(\.id).filter { !live.contains($0) }
        for id in stale { finish(id, .failed, reason: reason, at: date) }
        return stale
    }

    /// After a relaunch: nothing is running any more; each job waits to be picked up again.
    public mutating func relaunched() {
        for index in queue.indices where queue[index].status == .running {
            queue[index].status = .queued
            queue[index].waiting = false
        }
        for index in queue.indices { queue[index].waiting = false }
    }

    public mutating func clearHistory() { history.removeAll() }

    private mutating func pin() {
        let running = queue.filter { $0.status == .running }
        queue = running + queue.filter { $0.status != .running }
    }

    public static func decode(_ data: Data?) -> JobBoard {
        guard let data, let board = try? JSONDecoder().decode(JobBoard.self, from: data) else { return JobBoard() }
        return board
    }
    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
}

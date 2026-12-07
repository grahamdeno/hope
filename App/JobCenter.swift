import Foundation
import Observation
import HopeCore

/// Runs the job board (t138u): every queued or running job with its order, pause, cancel and a
/// history. Jobs ask for their turn before each step that needs the models (`waitTurn`); his order
/// decides who goes next, a paused job waits, and his chat replies always come first (that check
/// lives in ChatController.waitForChatTurn, which calls this). Saved across relaunches.
@Observable
@MainActor
final class JobCenter {
    static let shared = JobCenter()

    /// The job the current task works for, so the shared picture/text calls know whose turn it is.
    @TaskLocal static var current: UUID?

    private(set) var board: JobBoard {
        didSet { if board != oldValue { UserDefaults.standard.set(board.encoded(), forKey: Self.key) } }
    }
    private static let key = "jobBoard"
    private var cancelers: [UUID: @MainActor () -> Void] = [:]
    /// Which attempt of each job is the current one. A photo tried again keeps its id, so a delayed
    /// "finish this job" from the old attempt (finishSoon) must not end the new attempt's entry.
    private var attempts = AttemptCounter()
    private var outcomes: [UUID: @MainActor () -> (JobBoard.Status, String?)] = [:]
    /// Retry for a finished job, set by the chat screen (it has what the jobs need).
    var retry: (@MainActor (JobBoard.Entry) -> Bool)?
    private let launchedAt = Date()

    private init() {
        var saved = JobBoard.decode(UserDefaults.standard.data(forKey: Self.key))
        saved.relaunched()
        // Launch sweep (build 32): a fresh process has nothing running, so every saved entry is stale.
        // Jobs that really resume (downloads, comics) call track() again and come back on their own.
        saved.sweep(keeping: [], reason: "Hope was closed before it finished.")
        board = saved
        // Jobs from before the relaunch that nothing picked up again go to the history with Retry.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(45))
            self?.sweepUnclaimed()
        }
    }

    var hasWork: Bool { !board.queue.isEmpty }
    var running: JobBoard.Entry? { board.queue.first { $0.status == .running } }

    /// A job starts (or comes back after a relaunch, keeping its place and pause).
    func track(_ id: UUID, kind: JobBoard.Kind, title: String, cancel: @escaping @MainActor () -> Void,
               outcome: (@MainActor () -> (JobBoard.Status, String?))? = nil,
               pause: (@MainActor () -> Void)? = nil, resume: (@MainActor () -> Void)? = nil) {
        board.add(JobBoard.Entry(id: id, kind: kind, title: title.isEmpty ? kind.label : title))
        attempts.next(id)
        cancelers[id] = cancel
        outcomes[id] = outcome
        if let pause { pausers[id] = pause }
        if let resume { resumers[id] = resume }
    }
    /// Jobs that pause themselves (downloads stop and keep what came down).
    private var pausers: [UUID: @MainActor () -> Void] = [:]
    private var resumers: [UUID: @MainActor () -> Void] = [:]

    func progress(_ id: UUID, _ fraction: Double?, detail: String? = nil) {
        guard board.entry(id) != nil else { return }
        board.update(id, detail: detail, progress: fraction)
        if board.entry(id)?.status == .queued, board.entry(id)?.waiting == false { board.start(id) }
    }

    func finish(_ id: UUID, _ status: JobBoard.Status, reason: String? = nil) {
        cancelers[id] = nil
        outcomes[id] = nil
        pausers[id] = nil
        resumers[id] = nil
        board.finish(id, status, reason: reason)
    }

    /// Ends a job from what it left behind (a chat photo: its picture, or its note), a moment later.
    func finishSoon(_ id: UUID) {
        let attempt = attempts.current(id)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            // The same photo tried again in that second is a new attempt: this one's end is not its end.
            guard let self, self.board.entry(id) != nil, self.attempts.isCurrent(id, attempt) else { return }
            let (status, reason) = self.outcomes[id]?() ?? (.done, nil)
            if status.isFinished { self.finish(id, status, reason: reason) } else { self.setAside(id, detail: reason ?? "Waiting") }
        }
    }

    /// Paused when he left the app: still queued, picked up when he's back.
    func setAside(_ id: UUID, detail: String) {
        board.update(id, detail: detail)
        board.yield(id)
    }

    // MARK: Turns

    /// Only jobs with a live task can hold anyone up (build 32).
    func mayGo(_ id: UUID?) -> Bool { board.mayGo(id, live: Set(cancelers.keys)) }

    /// The picture has the model (it is loading or drawing), so it isn't a job waiting for a turn.
    func began(_ id: UUID) {
        guard board.entry(id) != nil else { return }
        board.start(id)
    }

    func setWaiting(_ id: UUID?, _ waiting: Bool) {
        guard let id, board.entry(id) != nil else { return }
        if waiting { board.yield(id) }
        board.setWaiting(id, waiting)
        if !waiting { board.start(id) }
    }

    // MARK: His controls

    func cancel(_ id: UUID) {
        let cancel = cancelers[id]
        finish(id, .cancelled, reason: "You cancelled it.")
        // Never picked up again after a relaunch, whatever kind of job it was (build 32).
        BackgroundRender.updateQueue { $0.remove(id) }
        cancel?()
    }

    /// Clear stuck jobs (build 32): every entry except the picture he is making is cancelled and
    /// dropped, and that picture's cancel action is not run. `keeping` nil clears every entry.
    func clearStuck(keeping livePhoto: UUID? = nil) {
        let callbacks = cancelers
        let ids = board.clearAll(keeping: livePhoto, reason: "You cleared stuck jobs.")
        for id in ids { pausers[id] = nil; resumers[id] = nil; outcomes[id] = nil; cancelers[id] = nil }
        BackgroundRender.updateQueue { $0.removeAll(except: livePhoto) }
        for id in ids { callbacks[id]?() }
    }

    /// Takes effect before its next step (a step already drawing finishes first).
    func pause(_ id: UUID) {
        board.pause(id)
        pausers[id]?()
    }
    func resume(_ id: UUID) {
        board.resume(id)
        resumers[id]?()
    }
    func reorder(_ ids: [UUID]) { board.reorder(ids) }
    func clearHistory() { board.clearHistory() }

    func canRetry(_ entry: JobBoard.Entry) -> Bool {
        switch entry.kind {
        case .chatPhoto, .comic, .nightly, .download: entry.status != .done
        case .chatGIF, .caption, .gif, .story: false
        }
    }

    func retryJob(_ entry: JobBoard.Entry) -> Bool { retry?(entry) ?? false }

    private func sweepUnclaimed() {
        for entry in board.queue where cancelers[entry.id] == nil && entry.startedAt ?? entry.createdAt < launchedAt {
            board.finish(entry.id, .failed, reason: "Hope was closed before it finished.")
        }
    }
}

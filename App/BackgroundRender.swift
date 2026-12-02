import Foundation
import HopeCore
import UIKit

/// Keeps a photo, chat GIF, comic, captioned photo or model download going when he leaves the app.
///
/// Uses the short extra background time every app gets, which is enough when the work is nearly done.
/// There is no continued-processing task and no system progress UI (those show a Dynamic Island /
/// Lock Screen banner with a stop button even when notifications are off). When the short time runs
/// out the job is checkpointed in `PendingRenders` and stopped cleanly; it runs again, same seed,
/// when he's back. No local notification is posted when it finishes while he's away.
@MainActor
final class BackgroundRender {
    static let shared = BackgroundRender()

    private struct Job {
        var fraction: Double = 0
        var shortTime: UIBackgroundTaskIdentifier = .invalid
        var expire: @MainActor () -> Void
        var ended = false
        var expired = false
    }

    private var jobs: [UUID: Job] = [:]
    private static let queueKey = "pendingRenders"
    /// What the last start did, for the UI test notes.
    private(set) var lastPlan = "none"

    // MARK: Saved queue

    static var queue: PendingRenders {
        get { PendingRenders.decode(UserDefaults.standard.data(forKey: queueKey)) }
        set { UserDefaults.standard.set(newValue.encoded(), forKey: queueKey) }
    }

    static func updateQueue(_ change: (inout PendingRenders) -> Void) {
        var queue = queue
        change(&queue)
        self.queue = queue
    }

    // MARK: Jobs

    /// Called as a picture starts (in front, from his tap or message). `expire` stops the render;
    /// the job stays in the saved queue so it runs again when he's back.
    func begin(job id: UUID, isGIF: Bool, seed: UInt32?, expire: @escaping @MainActor () -> Void) {
        begin(job: id, work: isGIF ? .gif : .photo, seed: seed, expire: expire)
    }

    /// Any job: a photo, GIF, comic, captioned photo or download. `id` is the message, comic or photo it makes.
    func begin(job id: UUID, work: BackgroundPolicy.Work, seed: UInt32?, expire: @escaping @MainActor () -> Void) {
        end(job: id, produced: false, keepQueued: true)
        Self.updateQueue { $0.add(.init(messageID: id, isGIF: work == .gif, seed: seed, work: work)) }
        var job = Job(expire: expire)
        job.shortTime = UIApplication.shared.beginBackgroundTask(withName: "picture") { [weak self] in
            MainActor.assumeIsolated { self?.shortTimeEnded(id) }
        }
        jobs[id] = job
        lastPlan = "short time"
    }

    func progress(job id: UUID, fraction: Double) {
        guard var job = jobs[id], !job.ended else { return }
        job.fraction = fraction
        jobs[id] = job
    }

    /// The render has stopped. `produced` is true when the picture was saved. `keepQueued` leaves it
    /// in the saved queue (checkpointed), for one stopped by expiry.
    func end(job id: UUID, produced: Bool, keepQueued: Bool = false) {
        // `produced` is kept so callers can still say whether the picture was saved; nothing is posted.
        _ = produced
        guard var job = jobs[id] else {
            if !keepQueued { Self.updateQueue { $0.remove(id) } }
            return
        }
        job.ended = true
        jobs[id] = nil
        if keepQueued {
            Self.updateQueue { $0.checkpoint(id, fraction: job.fraction) }
        } else {
            Self.updateQueue { $0.remove(id) }
        }
        if job.shortTime != .invalid { UIApplication.shared.endBackgroundTask(job.shortTime) }
    }

    /// Stops a job whose time ran out, leaving it checkpointed. Safe to call twice.
    private func expire(_ id: UUID) {
        guard var job = jobs[id], !job.ended, !job.expired else { return }
        job.expired = true
        jobs[id] = job
        Self.updateQueue { $0.checkpoint(id, fraction: job.fraction) }
        job.expire()
    }

    #if DEBUG
    /// The UI test's stand-in for the system taking the time back.
    func debugExpire(_ id: UUID) { expire(id) }
    #endif

    private func shortTimeEnded(_ id: UUID) {
        guard var job = jobs[id] else { return }
        let ending = job.shortTime
        job.shortTime = .invalid
        jobs[id] = job
        expire(id)
        if ending != .invalid { UIApplication.shared.endBackgroundTask(ending) }
    }
}

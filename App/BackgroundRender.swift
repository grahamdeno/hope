import BackgroundTasks
import Foundation
import HopeCore
import UIKit

/// Keeps a photo or chat GIF going when he leaves the app mid-picture.
///
/// - iOS 26: a continued processing task (he started the picture, so it counts as his own task), with
///   the system's progress UI; the GPU is asked for only when the system lists it as supported, and
///   the request is made again without it if that is refused.
/// - Always, alongside: the short extra time every app gets, which is enough when it's nearly done.
/// - When the time runs out (or on older iOS once the short time is up) the job is checkpointed in
///   `PendingRenders` and stopped cleanly; it runs again, same seed, when he's back.
/// - Done while he's away: a local notification that only says the picture is ready.
@MainActor
final class BackgroundRender {
    static let shared = BackgroundRender()

    private struct Job {
        var work: BackgroundPolicy.Work
        var fraction: Double = 0
        var shortTime: UIBackgroundTaskIdentifier = .invalid
        var continued: AnyObject?
        var expire: @MainActor () -> Void
        var ended = false
        var expired = false
    }

    private var jobs: [UUID: Job] = [:]
    private static var registered: Set<String> = []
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

    /// Any job: a photo, GIF, comic or captioned photo. `id` is the message, comic or photo it makes.
    func begin(job id: UUID, work: BackgroundPolicy.Work, seed: UInt32?, expire: @escaping @MainActor () -> Void) {
        end(job: id, produced: false, keepQueued: true)
        Self.updateQueue { $0.add(.init(messageID: id, isGIF: work == .gif, seed: seed, work: work)) }
        var job = Job(work: work, expire: expire)
        job.shortTime = UIApplication.shared.beginBackgroundTask(withName: "picture") { [weak self] in
            // The short time is up. With continued processing running this is not the end of it.
            MainActor.assumeIsolated { self?.shortTimeEnded(id) }
        }
        jobs[id] = job
        lastPlan = "short time"
        if #available(iOS 26.0, *) { submitContinued(id, work: work, attempt: UUID()) }
        Task { await Self.askForNoticesIfNeeded() }
    }

    func progress(job id: UUID, fraction: Double) {
        guard var job = jobs[id], !job.ended else { return }
        job.fraction = fraction
        jobs[id] = job
        if #available(iOS 26.0, *), let task = job.continued as? BGContinuedProcessingTask {
            task.progress.totalUnitCount = 1000
            task.progress.completedUnitCount = Int64((min(max(fraction, 0), 1) * 1000).rounded())
            task.updateTitle(BackgroundPolicy.title(job.work), subtitle: BackgroundPolicy.subtitle(fraction: fraction))
        }
    }

    /// The render has stopped. `produced` is true when the picture was saved. `keepQueued` leaves it
    /// in the saved queue (checkpointed), for one stopped by expiry.
    func end(job id: UUID, produced: Bool, keepQueued: Bool = false) {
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
        if produced, UIApplication.shared.applicationState != .active {
            Self.postReady(job.work, id: id)
        }
        if #available(iOS 26.0, *), let task = job.continued as? BGContinuedProcessingTask {
            if produced { task.progress.completedUnitCount = task.progress.totalUnitCount }
            task.setTaskCompleted(success: produced)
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
        if job.continued == nil { expire(id) }
        if ending != .invalid { UIApplication.shared.endBackgroundTask(ending) }
    }

    @available(iOS 26.0, *)
    private func submitContinued(_ id: UUID, work: BackgroundPolicy.Work, attempt: UUID) {
        // Unique per attempt: a picture tried again (Try again, resumed, paused for a reply) must
        // not register an identifier that was registered before; the system ends the app if it is.
        let identifier = BackgroundPolicy.identifier(job: attempt)
        guard !Self.registered.contains(identifier) else { lastPlan = "short time (already registered)"; return }
        Self.registered.insert(identifier)
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else { return }
                guard let self, var job = self.jobs[id], !job.ended else {
                    task.setTaskCompleted(success: false)
                    return
                }
                task.progress.totalUnitCount = 1000
                task.progress.completedUnitCount = Int64((job.fraction * 1000).rounded())
                task.expirationHandler = { [weak self] in
                    // He stopped it from the system UI, or the system needed the time back.
                    Task { @MainActor in self?.expire(id) }
                }
                job.continued = task
                self.jobs[id] = job
            }
        }
        guard registered else { lastPlan = "short time (register refused)"; return }
        let plan = BackgroundPolicy.plan(continuedAvailable: true, gpuSupported: BGTaskScheduler.supportedResources.contains(.gpu))
        func request(gpu: Bool) -> BGContinuedProcessingTaskRequest {
            let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: BackgroundPolicy.title(work),
                                                           subtitle: BackgroundPolicy.subtitle(fraction: 0))
            request.strategy = .fail
            if gpu { request.requiredResources = .gpu }
            return request
        }
        do {
            if case .continuedProcessing(gpu: true) = plan {
                do {
                    try BGTaskScheduler.shared.submit(request(gpu: true))
                    lastPlan = "continued processing (gpu)"
                    return
                } catch {
                    // Not allowed the GPU here; the model runs on the Neural Engine anyway.
                }
            }
            try BGTaskScheduler.shared.submit(request(gpu: false))
            lastPlan = "continued processing"
        } catch {
            lastPlan = "short time (\(error.localizedDescription))"
        }
    }

    // MARK: Notice

    private static func askForNoticesIfNeeded() async { await InitiativeNotifications.askIfUndecided() }

    static func postReady(_ work: BackgroundPolicy.Work, id: UUID) { InitiativeNotifications.pictureReady(work, id: id) }
}

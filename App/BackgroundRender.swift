import BackgroundTasks
import Foundation
import HopeCore
import UIKit

/// Keeps a photo, chat GIF, comic, captioned photo or model download going when he leaves the app.
///
/// - iOS 26: a continued processing task, with the system's progress UI. The title and subtitle are
///   generic ("Working" / "Processing…") and never name the kind of work. The GPU is asked for only
///   when the system lists it as supported, and the request is made again without it if that is refused.
/// - Always, alongside: the short extra time every app gets, which is enough when it's nearly done.
/// - When the time runs out (or on older iOS once the short time is up) the job is checkpointed in
///   `PendingRenders` and stopped cleanly; it runs again, same seed, when he's back.
/// - No local notification is posted when it finishes while he's away.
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
        /// When it started and when its progress last moved, for the cap (`sweep`).
        var startedAt = Date()
        var movedAt = Date()
        /// A reservation made at his photo request, not yet handed to a photo.
        var reservation = false
    }

    /// A reservation that hasn't become a photo by then is let go (her writing plus the photo model's
    /// load and warm-up fit well inside it). Any job whose progress hasn't moved for `stillLimit` is
    /// stopped too (checkpointed, so it runs again when he's back). The system's background time and
    /// its indicator never stay open on their own.
    static let reservationLimit: TimeInterval = 15 * 60
    static let stillLimit: TimeInterval = 20 * 60
    private var sweeper: Task<Void, Never>?

    private func startSweeper() {
        guard sweeper == nil else { return }
        sweeper = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self else { return }
                self.sweep(now: Date())
                if self.jobs.isEmpty { self.sweeper = nil; return }
            }
        }
    }

    /// Ends reservations past their limit and jobs that stopped moving.
    func sweep(now: Date) {
        for (id, job) in jobs where !job.ended {
            if job.reservation, now.timeIntervalSince(job.startedAt) > Self.reservationLimit {
                EngineLog.add("background time let go: no photo started within 15 minutes of the request")
                end(job: id, produced: false)
            } else if !job.reservation, now.timeIntervalSince(job.movedAt) > Self.stillLimit {
                EngineLog.add("background \(job.work) stopped: no progress for 20 minutes")
                expire(id)
                // Whatever the job's own stop does, the system time is given back now.
                end(job: id, produced: false, keepQueued: true)
            }
        }
    }

    /// He's back in Hope: a reservation that no photo is using is let go at once. `inUse` lists the
    /// reservations a reply or photo still owns.
    func releaseUnusedReservations(except inUse: Set<UUID>) {
        for (id, job) in jobs where job.reservation && !job.ended && !inUse.contains(id) {
            EngineLog.add("background time let go: the request didn't become a photo")
            end(job: id, produced: false)
        }
    }

    private var jobs: [UUID: Job] = [:]
    /// A reservation handed over to the photo it was for: the system callbacks made under the
    /// reservation's id find the job under the photo's id.
    private var aliases: [UUID: UUID] = [:]

    private func resolve(_ id: UUID) -> UUID {
        var id = id
        var hops = 0
        while let next = aliases[id], hops < 8 { id = next; hops += 1 }
        return id
    }
    private static var registered: Set<String> = []
    private static let queueKey = "pendingRenders"
    /// What the last start did, for the UI test notes and the engine log.
    private(set) var lastPlan = "none" {
        didSet { if lastPlan != "none" { EngineLog.add("background plan: \(lastPlan)") } }
    }

    // MARK: App in front or not

    private static var watching: [NSObjectProtocol] = []

    /// Called once at launch. Keeps `CIRender.inBackground` right (the finishing steps switch to the
    /// CPU there), and notes in the engine log what was running when he left, so a photo that didn't
    /// finish with the screen off can be traced (Settings > Models > Advanced).
    static func watchAppState() {
        guard watching.isEmpty else { return }
        // Her chat model moves to the CPU in the background instead of stopping (no background GPU).
        LLMEngine.inBackground = { CIRender.inBackground }
        LLMEngine.note = { EngineLog.add($0) }
        // A night job can start Hope straight into the background, with no "entered background" event:
        // start from the real state so her chat and vision models use the CPU there from the first token.
        // (Read on the next main-queue turn: at App init UIApplication may not be set up yet.)
        DispatchQueue.main.async {
            if UIApplication.shared.applicationState == .background { CIRender.inBackground = true }
        }
        let center = NotificationCenter.default
        watching.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            CIRender.inBackground = true
            MainActor.assumeIsolated { shared.noteLeft() }
        })
        watching.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            CIRender.inBackground = false
        })
        watching.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            CIRender.inBackground = false
        })
        watching.append(center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard !shared.jobs.isEmpty else { return }
                EngineLog.add("screen locked with \(shared.jobs.count) job(s) running")
            }
        })
    }

    private func noteLeft() {
        guard !jobs.isEmpty else { return }
        var gpu = "n/a"
        if #available(iOS 26.0, *) { gpu = BGTaskScheduler.supportedResources.contains(.gpu) ? "yes" : "no (Neural Engine only)" }
        let running = jobs.values.map { job in
            let kind = job.continued != nil ? "continued processing" : (job.shortTime != .invalid ? "short time only" : "no time")
            return "\(job.work) \(Int((job.fraction * 100).rounded()))% (\(kind))"
        }.joined(separator: ", ")
        EngineLog.add("left Hope while running: \(running); background GPU: \(gpu)")
    }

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
        var job = Job(work: work, expire: expire)
        job.shortTime = UIApplication.shared.beginBackgroundTask(withName: "task") { [weak self] in
            // The short time is up. With continued processing running this is not the end of it.
            MainActor.assumeIsolated { self?.shortTimeEnded(id) }
        }
        jobs[id] = job
        startSweeper()
        lastPlan = "short time"
        if #available(iOS 26.0, *) { submitContinued(id, work: work, attempt: UUID()) }
    }

    // MARK: Reserved at his tap

    /// He just asked for a photo (Hope is in front, so iOS allows it). The background time is asked
    /// for now, before she writes, picks the photo and the photo model loads and warms up, so leaving
    /// at any of those steps is covered, not only once the drawing starts. Not in the saved queue: it
    /// isn't a picture yet. `handOver` moves it to the photo; `end` lets it go if no photo comes.
    func reserve(job id: UUID, expire: @escaping @MainActor () -> Void) {
        guard jobs[id] == nil else { return }
        var job = Job(work: .photo, expire: expire)
        job.reservation = true
        job.shortTime = UIApplication.shared.beginBackgroundTask(withName: "task") { [weak self] in
            MainActor.assumeIsolated { self?.shortTimeEnded(id) }
        }
        jobs[id] = job
        startSweeper()
        EngineLog.add("background time asked for at the photo request")
        if #available(iOS 26.0, *) { submitContinued(id, work: .photo, attempt: UUID()) }
    }

    /// The photo the reservation was for starts: the same system time carries on under the photo's
    /// id, now in the saved queue. False when there was nothing live to hand over.
    func handOver(from reservation: UUID, to id: UUID, work: BackgroundPolicy.Work, seed: UInt32?,
                  expire: @escaping @MainActor () -> Void) -> Bool {
        let reserved = resolve(reservation)
        guard reserved != id, var job = jobs[reserved], !job.ended, !job.expired else { return false }
        jobs[reserved] = nil
        aliases[reserved] = id
        job.work = work
        job.expire = expire
        job.reservation = false
        job.movedAt = Date()
        jobs[id] = job
        Self.updateQueue { $0.add(.init(messageID: id, isGIF: work == .gif, seed: seed, work: work)) }
        EngineLog.add("background time handed to the \(work) as it starts")
        return true
    }

    func progress(job id: UUID, fraction: Double) {
        guard var job = jobs[id], !job.ended else { return }
        if fraction != job.fraction { job.movedAt = Date() }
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
    func end(job requested: UUID, produced: Bool, keepQueued: Bool = false) {
        let id = resolve(requested)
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
        if #available(iOS 26.0, *), let task = job.continued as? BGContinuedProcessingTask {
            if produced { task.progress.completedUnitCount = task.progress.totalUnitCount }
            task.setTaskCompleted(success: produced)
        }
        if job.shortTime != .invalid { UIApplication.shared.endBackgroundTask(job.shortTime) }
    }

    /// The drawing part is done but the job still waits for him (the photo check needs the GPU, which
    /// iOS doesn't give an iPhone app in the background). The system progress is closed as finished,
    /// so nothing expires and redraws it; the job stays in the saved queue until `end` removes it, so
    /// a Hope that iOS closes meanwhile shows Try again instead of losing it silently.
    func drawingDone(job id: UUID) {
        guard var job = jobs[id], !job.ended else { return }
        job.fraction = 1
        jobs[id] = job
        end(job: id, produced: true, keepQueued: true)
    }

    /// Stops a job whose time ran out, leaving it checkpointed. Safe to call twice.
    private func expire(_ requested: UUID) {
        let id = resolve(requested)
        guard var job = jobs[id], !job.ended, !job.expired else { return }
        EngineLog.add("background time ran out for a \(job.work) at \(Int((job.fraction * 100).rounded()))%; it runs again when you're back")
        job.expired = true
        jobs[id] = job
        Self.updateQueue { $0.checkpoint(id, fraction: job.fraction) }
        job.expire()
    }

    // MARK: Background processing tasks (t269u)

    /// How many BGProcessingTasks are running now (the nightly comic, the queued-jobs try).
    private static var processingGrants = 0

    func holdProcessingGrant() { Self.processingGrants += 1 }

    /// The processing task ended. In the background, any job whose short time already ran out (and
    /// has no continued processing) is stopped now, checkpointed, as it would have been without it.
    func releaseProcessingGrant() {
        Self.processingGrants = max(0, Self.processingGrants - 1)
        guard Self.processingGrants == 0, UIApplication.shared.applicationState == .background else { return }
        for (id, job) in jobs where job.shortTime == .invalid && job.continued == nil && !job.ended { expire(id) }
    }

    /// iOS wants the background time back: stop every job cleanly, checkpointed.
    func expireAll() {
        for id in Array(jobs.keys) { expire(id) }
    }

    #if DEBUG
    /// The UI test's stand-in for the system taking the time back.
    func debugExpire(_ id: UUID) { expire(id) }
    #endif

    private func shortTimeEnded(_ requested: UUID) {
        let id = resolve(requested)
        guard var job = jobs[id] else { return }
        let ending = job.shortTime
        job.shortTime = .invalid
        jobs[id] = job
        // Inside a background processing task (the nightly comic, or the queued-jobs try) the task's
        // own expiry stops the job (expireAll), not the short time.
        if job.continued == nil && Self.processingGrants == 0 { expire(id) }
        if ending != .invalid { UIApplication.shared.endBackgroundTask(ending) }
    }

    @available(iOS 26.0, *)
    private func submitContinued(_ id: UUID, work: BackgroundPolicy.Work, attempt: UUID) {
        // Unique per attempt: a job tried again (Try again, resumed, paused for a reply) must
        // not register an identifier that was registered before; the system ends the app if it is.
        let identifier = BackgroundPolicy.identifier(job: attempt)
        guard !Self.registered.contains(identifier) else { lastPlan = "short time (already registered)"; return }
        Self.registered.insert(identifier)
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else { return }
                guard let self else {
                    task.setTaskCompleted(success: false)
                    return
                }
                let key = self.resolve(id)
                guard var job = self.jobs[key], !job.ended else {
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
                self.jobs[key] = job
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
}

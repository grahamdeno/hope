import Foundation

/// Picture jobs (a photo or a chat GIF) that have not finished, kept across a trip to the background
/// and across the app being closed by the system, so each one picks up when he's back.
///
/// A job is written when it starts and removed when it finishes, fails, or he stops it. When the
/// system takes the background time away the job is left in, with how far it got. On return it runs
/// again from the first step with the same seed and settings, so the picture comes out the same
/// (the pinned image pipeline cannot be handed latents part-way through its schedule).
public struct PendingRenders: Codable, Equatable, Sendable {
    public struct Job: Codable, Equatable, Sendable {
        public var messageID: UUID
        public var isGIF: Bool
        /// What kind of job (nil in queues saved by build 14: a photo or, with `isGIF`, a GIF).
        public var work: BackgroundPolicy.Work?
        public var kind: BackgroundPolicy.Work { work ?? (isGIF ? .gif : .photo) }
        public var seed: UInt32?
        /// 0...1, how far it got when it was last checkpointed.
        public var fraction: Double
        public var startedAt: Date
        public var checkpointedAt: Date?

        public init(messageID: UUID, isGIF: Bool, seed: UInt32?, fraction: Double = 0, startedAt: Date = Date(), checkpointedAt: Date? = nil,
                    work: BackgroundPolicy.Work? = nil) {
            self.messageID = messageID
            self.isGIF = isGIF
            self.work = work
            self.seed = seed
            self.fraction = fraction
            self.startedAt = startedAt
            self.checkpointedAt = checkpointedAt
        }
    }

    /// Jobs older than this are dropped rather than run long after he asked.
    public static let maxAge: TimeInterval = 24 * 3600
    /// Never more than this many waiting (one runs at a time).
    public static let maxJobs = 8

    public private(set) var jobs: [Job]

    public init(jobs: [Job] = []) { self.jobs = jobs }

    /// Reads saved jobs. Anything unreadable gives an empty list rather than a crash or a half list.
    public static func decode(_ data: Data?) -> PendingRenders {
        guard let data, let decoded = try? JSONDecoder().decode(PendingRenders.self, from: data) else { return PendingRenders() }
        var clean = PendingRenders()
        for job in decoded.jobs where job.fraction.isFinite { clean.add(job) }
        return clean
    }

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }

    /// Adds or replaces the job for that message (never two for one message), keeping the newest few.
    public mutating func add(_ job: Job) {
        var job = job
        job.fraction = min(max(job.fraction, 0), 1)
        jobs.removeAll { $0.messageID == job.messageID }
        jobs.append(job)
        if jobs.count > Self.maxJobs { jobs.removeFirst(jobs.count - Self.maxJobs) }
    }

    public mutating func remove(_ id: UUID) { jobs.removeAll { $0.messageID == id } }

    /// Drops every saved picture except `keep` (the one he is making). Nil drops the whole queue.
    public mutating func removeAll(except keep: UUID? = nil) {
        if let keep {
            jobs.removeAll { $0.messageID != keep }
        } else {
            jobs.removeAll()
        }
    }

    /// Marks how far a job got when its background time ran out. Also refreshes `startedAt` so a
    /// long overnight comic is not dropped after `maxAge` while it is still being picked up.
    public mutating func checkpoint(_ id: UUID, fraction: Double, at date: Date = Date()) {
        guard let index = jobs.firstIndex(where: { $0.messageID == id }) else { return }
        jobs[index].fraction = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        jobs[index].checkpointedAt = date
        jobs[index].startedAt = date
    }

    /// Refreshes `startedAt` so an in-progress job is not treated as stale.
    public mutating func touch(_ id: UUID, at date: Date = Date()) {
        guard let index = jobs.firstIndex(where: { $0.messageID == id }) else { return }
        jobs[index].startedAt = date
    }

    /// The jobs to run again now, oldest first; stale ones are dropped.
    /// Fresh launch (build 30): chat photos and chat GIFs left from before Hope closed are not started
    /// again on their own (one that hung would come back every launch). They are taken out of the
    /// queue and their message ids returned, so each can show Try again. Comics are handled by ComicJobs.
    public mutating func dropChatPictures() -> [UUID] {
        let dropped = jobs.filter { $0.kind == .photo || $0.kind == .gif }.map(\.messageID)
        jobs.removeAll { $0.kind == .photo || $0.kind == .gif }
        return dropped
    }

    public mutating func takeResumable(now: Date = Date()) -> [Job] {
        jobs.removeAll { now.timeIntervalSince($0.startedAt) > Self.maxAge || $0.startedAt > now.addingTimeInterval(60) }
        return jobs
    }
}

/// How a picture keeps going when he leaves the app.
public enum BackgroundPlan: Equatable, Sendable {
    /// iOS 26 continued processing: runs on with the system's progress UI until done or stopped.
    case continuedProcessing(gpu: Bool)
    /// The short extra time every app gets; enough to finish work that is nearly done.
    case shortTime
}

public enum BackgroundPolicy {
    /// What keeps going in the background.
    public enum Work: String, Codable, Sendable { case photo, gif, comic, caption, download }

    /// The system banner title. The same generic wording for every kind of job; never names the work.
    public static func title(_ work: Work) -> String {
        switch work {
        case .photo, .gif, .comic, .caption, .download: "Working"
        }
    }

    /// Ready-notice wording (tests and in-app copy only; it is never posted as a notification).
    public static func readyNotice(_ work: Work) -> String {
        switch work {
        case .photo: "Your photo is ready"
        case .gif: "Your GIF is ready"
        case .comic: "Your comic is ready"
        case .caption: "Your captioned photo is ready"
        case .download: "Your download is finished"
        }
    }

    /// Continued processing when the system offers it; the GPU is asked for only when the system
    /// lists it as supported (the image model runs on the CPU and Neural Engine either way).
    public static func plan(continuedAvailable: Bool, gpuSupported: Bool) -> BackgroundPlan {
        continuedAvailable ? .continuedProcessing(gpu: gpuSupported) : .shortTime
    }

    /// System banner wording. Generic for every job; never names the kind of work.
    public static func title(isGIF: Bool) -> String { title(isGIF ? .gif : .photo) }
    /// Shown under the title. "Processing…" until the job is nearly finished, then "Almost done…".
    public static let almostDoneThreshold = 0.9
    public static func subtitle(fraction: Double) -> String {
        let value = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        return value >= almostDoneThreshold ? "Almost done…" : "Processing…"
    }
    public static func readyNotice(isGIF: Bool) -> String { readyNotice(isGIF ? .gif : .photo) }

    /// The task identifier for one job, under the wildcard in Info.plist. Neutral wording only.
    public static let identifierPrefix = "com.grahamdeno.hope.task."
    public static func identifier(job: UUID) -> String { identifierPrefix + job.uuidString }
}

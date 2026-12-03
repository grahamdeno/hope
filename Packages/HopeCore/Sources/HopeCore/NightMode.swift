import Foundation

/// Night mode (t269u): iOS does not let big picture jobs run with Hope closed, so for overnight
/// work he leaves Hope open on the charger with a near-black screen. These are the pure rules the
/// app follows while that screen is up: when to pause, when to end, and what the small status line
/// says. No I/O, so they can be tested off the phone.
public enum NightMode {
    /// Default hour (local, 0...23) night mode ends on its own: 7 AM.
    public static let defaultEndHour = 7
    /// Below this battery level, not charging, the jobs pause.
    public static let lowBattery = 0.20
    /// Once paused for a low battery, it picks up again only at this level (or on the charger), so it
    /// doesn't flick between paused and running around 20%.
    public static let resumeBattery = 0.25
    /// Night mode doesn't end as "all done" in its first minute: jobs left from before take a moment
    /// to come back onto the queue after he starts it.
    public static let doneGrace: TimeInterval = 60
    /// Identifier of the bonus background processing task for queued jobs (Info.plist lists it).
    public static let queuedJobsIdentifier = "com.grahamdeno.hope.queued-jobs"
    /// Earliest the bonus background try is asked for after he leaves Hope.
    public static let backgroundTryDelay: TimeInterval = 15 * 60

    /// What the phone is doing right now.
    public struct Phone: Equatable, Sendable {
        /// Plugged in (charging or full).
        public var charging: Bool
        /// 0...1, or nil when the phone doesn't say (the Simulator).
        public var batteryLevel: Double?
        public var thermal: NightlyComic.ThermalBand

        public init(charging: Bool, batteryLevel: Double?, thermal: NightlyComic.ThermalBand) {
            self.charging = charging
            self.batteryLevel = batteryLevel
            self.thermal = thermal
        }
    }

    public enum PauseReason: String, Codable, Sendable, Equatable {
        case tooHot, lowBattery
    }

    /// Why the jobs should be paused now, if at all. Heat (serious or critical) always pauses. A battery
    /// under 20% pauses only when not charging, and once paused for that it waits for 25% or the charger.
    public static func pauseReason(_ phone: Phone, current: PauseReason? = nil) -> PauseReason? {
        if phone.thermal.shouldPause { return .tooHot }
        guard !phone.charging, let level = phone.batteryLevel, level >= 0, level.isFinite else { return nil }
        let threshold = current == .lowBattery ? resumeBattery : lowBattery
        return level < threshold ? .lowBattery : nil
    }

    /// Show the "plug the phone in" warning.
    public static func warnNotCharging(_ phone: Phone) -> Bool { !phone.charging }

    /// The nightly comic's reason for waiting, in night mode terms (it reuses the comic's own pause loop).
    public static func comicReason(_ reason: PauseReason) -> NightlyComic.UnfinishedReason {
        switch reason {
        case .tooHot: .tooHot
        case .lowBattery: .noCharger
        }
    }

    // MARK: Ending

    /// When night mode started at `startedAt` ends on its own: the next `endHour`:00 after it started.
    public static func endDate(startedAt: Date, endHour: Int, calendar: Calendar) -> Date {
        let hour = min(max(endHour, 0), 23)
        let today = calendar.startOfDay(for: startedAt)
        let todayEnd = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: today) ?? today
        if todayEnd > startedAt { return todayEnd }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(24 * 3600)
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: tomorrow) ?? tomorrow.addingTimeInterval(TimeInterval(hour) * 3600)
    }

    /// Whether tonight's comic still has to be made before night mode ends. A comic already under way
    /// (and not finished) counts. A new one counts only if its midnight window opens before night mode
    /// ends and it hasn't been made for that night. `blocked` (a model missing) means it can't run, so
    /// night mode doesn't wait for it.
    public static func nightlyPending(settings: NightlyComicSettings, state: NightlyComicState, now: Date,
                                      endsAt: Date, calendar: Calendar, blocked: Bool = false) -> Bool {
        let settings = settings.normalized
        guard settings.enabled, !blocked else { return false }
        if state.currentComicID != nil, let start = state.windowStart,
           NightlyComic.isOpenAttempt(windowStart: start, now: now, calendar: calendar),
           !state.finished(in: start, calendar: calendar) {
            return true
        }
        let window = NightlyComic.workWindow(now: now, calendar: calendar, readyByHour: settings.readyByHour)
        guard window.start < endsAt else { return false }
        return !state.finished(in: window.start, calendar: calendar)
    }

    public enum EndReason: String, Sendable, Equatable {
        /// The morning end time came.
        case morning
        /// Nothing left: the queue is empty and the nightly comic is done (or not on).
        case allDone
    }

    /// The work still to do. `runnableJobs` counts queued or running jobs, and ones night mode itself
    /// paused; jobs he paused himself don't keep night mode up.
    public struct Work: Equatable, Sendable {
        public var runnableJobs: Int
        public var nightlyPending: Bool

        public init(runnableJobs: Int, nightlyPending: Bool) {
            self.runnableJobs = max(0, runnableJobs)
            self.nightlyPending = nightlyPending
        }

        public var isEmpty: Bool { runnableJobs == 0 && !nightlyPending }
    }

    public static func shouldEnd(now: Date, startedAt: Date, endsAt: Date, work: Work) -> EndReason? {
        if now >= endsAt { return .morning }
        if work.isEmpty, now.timeIntervalSince(startedAt) >= doneGrace { return .allDone }
        return nil
    }

    // MARK: Words

    /// The one small status line under the clock. Never names a job (the screen may be seen).
    public static func statusLine(work: Work, paused: PauseReason?, nightlyWaitingForMidnight: Bool) -> String {
        if let paused {
            switch paused {
            case .tooHot: return "Paused: the phone is too warm. It picks up when it cools down."
            case .lowBattery: return "Paused: the battery is under 20%. Plug the phone in to keep going."
            }
        }
        var parts: [String] = []
        if work.runnableJobs > 0 { parts.append(work.runnableJobs == 1 ? "1 job left" : "\(work.runnableJobs) jobs left") }
        if work.nightlyPending {
            parts.append(nightlyWaitingForMidnight ? "the nightly comic starts at midnight" : "the nightly comic is on")
        }
        if parts.isEmpty { return "Nothing left to do." }
        let line = parts.joined(separator: " · ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    public static func endedLine(_ reason: EndReason) -> String {
        switch reason {
        case .morning: "Night mode ended for the morning."
        case .allDone: "Night mode ended: everything finished."
        }
    }

    /// Shown on a job that stopped because he left Hope (not in night mode).
    public static let leftAppNote = "Paused when you left Hope. Resumes when you open Hope."
    public static let leftAppGIFNote = "Paused when you left Hope. The GIF starts over when you open Hope."

    /// Settings footer: what iOS allows, plainly.
    public static let settingsFooter = "iOS doesn't let big picture jobs (photos, GIFs, comics) run with Hope closed: when you leave Hope, a job pauses and resumes when you open Hope. For overnight jobs, start Night mode and leave Hope open on the charger. The screen goes almost black, the phone doesn't lock, and the queued jobs and the nightly comic run one after another. It pauses if the phone gets too warm or the battery drops under 20% off the charger, and ends at the time below or when everything is done. Pressing the side button or leaving Hope pauses the jobs."
}

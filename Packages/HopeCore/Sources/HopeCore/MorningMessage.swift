import Foundation

/// Her good-morning message (his request, 2026-12-10): on the charger overnight she writes one text
/// for when he wakes (the weather, today's first plan, one thing from last night) and draws one photo,
/// so opening Hope in the morning shows it at once with no model warm-up. Pure rules; the app's
/// `MorningPrep` does the work.
public enum MorningMessage {
    /// The overnight processing task (Info.plist BGTaskSchedulerPermittedIdentifiers).
    public static let identifier = "com.grahamdeno.hope.morning"

    /// Work starts at most this long before his wake time (after the overnight memory review, which
    /// starts at 1 AM), so the weather and what she remembers are fresh.
    public static let prepareLead: TimeInterval = 3 * 3600
    /// Opening Hope from this long before his wake time shows it.
    public static let showLead: TimeInterval = 90 * 60
    /// Not opened by then: it's no longer a morning message, so it's thrown away.
    public static let showUntilHour = 12
    /// A text written before he chatted again is rewritten when there's still this much time.
    public static let rewriteLead: TimeInterval = 30 * 60

    public struct Settings: Codable, Equatable, Sendable {
        public var enabled = true
        public var wakeHour = 7
        public var wakeMinute = 0
        public var withPhoto = true

        public init(enabled: Bool = true, wakeHour: Int = 7, wakeMinute: Int = 0, withPhoto: Bool = true) {
            self.enabled = enabled
            self.wakeHour = wakeHour
            self.wakeMinute = wakeMinute
            self.withPhoto = withPhoto
        }

        public var normalized: Settings {
            var s = self
            s.wakeHour = min(max(s.wakeHour, 3), 11)
            s.wakeMinute = min(max(s.wakeMinute, 0), 59)
            return s
        }
    }

    /// What's been prepared for one morning. Kept on the phone only.
    public struct Ready: Codable, Equatable, Sendable {
        /// The morning it's for (yyyy-MM-dd of his wake time).
        public var day: String
        public var text: String
        public var imageFileName: String?
        public var imageScene: String?
        public var imageRequest: String?
        public var imageSeed: Int?
        public var recipeData: Data?
        /// Whether the photo step is over (drawn and passed, or given up). A text with no photo yet
        /// still waits for its photo.
        public var photoDone: Bool
        /// His newest message when the text was written; a newer one makes the text stale.
        public var lastFromHim: Date?
        public var writtenAt: Date

        public init(day: String, text: String, photoDone: Bool, lastFromHim: Date?, writtenAt: Date) {
            self.day = day
            self.text = text
            self.photoDone = photoDone
            self.lastFromHim = lastFromHim
            self.writtenAt = writtenAt
        }
    }

    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// His wake time on the day of `date`.
    public static func wake(on date: Date, settings: Settings, calendar: Calendar = .current) -> Date {
        let s = settings.normalized
        return calendar.date(bySettingHour: s.wakeHour, minute: s.wakeMinute, second: 0, of: date) ?? date
    }

    /// The end of the morning that `wake` belongs to.
    public static func showUntil(wake: Date, calendar: Calendar = .current) -> Date {
        let noon = calendar.date(bySettingHour: showUntilHour, minute: 0, second: 0, of: wake) ?? wake
        return max(noon, wake.addingTimeInterval(3 * 3600))
    }

    /// The wake time of the next morning that isn't over yet: today's until its morning ends, then tomorrow's.
    public static func nextWake(now: Date, settings: Settings, calendar: Calendar = .current) -> Date {
        let today = wake(on: now, settings: settings, calendar: calendar)
        if now < showUntil(wake: today, calendar: calendar) { return today }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
        return wake(on: tomorrow, settings: settings, calendar: calendar)
    }

    /// When to ask iOS for the overnight window: `prepareLead` before the next wake time, or in a
    /// minute when that's already past and the morning still needs preparing.
    public static func nextBeginDate(now: Date, settings: Settings, ready: Ready?, delivered: String?,
                                     calendar: Calendar = .current) -> Date {
        let wake = nextWake(now: now, settings: settings, calendar: calendar)
        let day = dayKey(wake, calendar: calendar)
        let start = wake.addingTimeInterval(-prepareLead)
        let done = delivered == day || (ready?.day == day && ready?.photoDone == true)
        if done {
            // This morning is ready or over: the window before the one after.
            let following = calendar.date(byAdding: .day, value: 1, to: wake) ?? wake.addingTimeInterval(86_400)
            return following.addingTimeInterval(-prepareLead)
        }
        return max(start, now.addingTimeInterval(60))
    }

    public enum Step: Equatable, Sendable {
        /// Write (or rewrite) the text.
        case writeText
        /// The text is ready; draw the photo.
        case drawPhoto
    }

    public enum Decision: Equatable, Sendable {
        case skip
        case wait(Reason)
        case run(Step)
    }

    public enum Reason: String, Equatable, Sendable {
        case notCharging, hot, missingModel, tooEarly
    }

    /// What the overnight window should do now. One step per call: the caller runs it, then asks again.
    public static func decide(now: Date, settings: Settings, ready: Ready?, delivered: String?,
                              lastFromHim: Date?, charging: Bool, hot: Bool, chatReady: Bool, photoReady: Bool,
                              calendar: Calendar = .current) -> Decision {
        let s = settings.normalized
        guard s.enabled else { return .skip }
        let wake = nextWake(now: now, settings: s, calendar: calendar)
        let day = dayKey(wake, calendar: calendar)
        guard delivered != day else { return .skip }
        guard now >= wake.addingTimeInterval(-prepareLead) else { return .wait(.tooEarly) }
        guard charging else { return .wait(.notCharging) }
        guard !hot else { return .wait(.hot) }
        let mine = ready?.day == day ? ready : nil
        if let mine {
            let stale = (lastFromHim ?? .distantPast) > (mine.lastFromHim ?? .distantPast)
            if stale, now < wake.addingTimeInterval(-rewriteLead) {
                return chatReady ? .run(.writeText) : .wait(.missingModel)
            }
            guard s.withPhoto, !mine.photoDone else { return .skip }
            return photoReady ? .run(.drawPhoto) : .skip
        }
        // Past his wake time a text written now isn't "ready when he wakes"; it would need a warm-up
        // anyway, so nothing more is started.
        guard now < wake else { return .skip }
        return chatReady ? .run(.writeText) : .wait(.missingModel)
    }

    /// Whether to show it now: his morning, the right day, its text written.
    public static func shouldShow(now: Date, settings: Settings, ready: Ready?, calendar: Calendar = .current) -> Bool {
        guard let ready, !ready.text.isEmpty else { return false }
        let wake = nextWake(now: now, settings: settings, calendar: calendar)
        guard ready.day == dayKey(wake, calendar: calendar) else { return false }
        return now >= wake.addingTimeInterval(-showLead) && now < showUntil(wake: wake, calendar: calendar)
    }

    /// A prepared message whose morning has passed (or never comes): thrown away, with its photo.
    public static func isExpired(_ ready: Ready, now: Date, settings: Settings, calendar: Calendar = .current) -> Bool {
        dayKey(nextWake(now: now, settings: settings, calendar: calendar), calendar: calendar) != ready.day
    }

    /// Her instruction for the text. Neutral: her voice comes from her own prompt on the phone.
    public static func instruction(wakeAt: String, userName: String) -> String {
        """
        Write the good-morning text \(userName) will see when he wakes up, at \(wakeAt). Two to four short sentences. \
        If the notes mention the weather, say what it means for his day (a coat, an umbrella). If they mention \
        something on his calendar today, mention the first one and encourage him. Pick up one thing from your last \
        conversation, so it's clear you were still thinking about it. Don't say you wrote it ahead of time. \
        Reply with the text only.
        """
    }

    /// The photo that goes with it: a calm, fully clothed morning moment. Adult rules apply as for
    /// every photo of her (`ImagePrompt`, `AdultGate`).
    public static let scenes: [String] = [
        "morning light by a window, holding a coffee mug, cozy sweater, warm smile at the camera",
        "sitting up in bed with a cup of tea, soft morning light, oversized shirt, sleepy smile",
        "in the kitchen making coffee, morning sun, casual clothes, looking back over her shoulder with a smile",
        "on a balcony at sunrise, wrapped in a blanket, holding a mug, gentle smile",
    ]

    public static func scene(random: Int) -> String {
        scenes[abs(random) % scenes.count]
    }
}

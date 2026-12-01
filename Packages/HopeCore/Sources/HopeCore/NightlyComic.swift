import Foundation

/// Settings for the optional overnight comic, kept on the phone.
public struct NightlyComicSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Pages in each night's comic (1...`Comics.maxPages`).
    public var pageCount: Int
    /// Local hour (0...23) the comic should be ready by. Default 7, meaning 7 AM.
    public var readyByHour: Int

    public init(enabled: Bool = false, pageCount: Int = NightlyComic.defaultPageCount,
                readyByHour: Int = NightlyComic.defaultReadyByHour) {
        self.enabled = enabled
        self.pageCount = pageCount
        self.readyByHour = readyByHour
    }

    public var normalized: NightlyComicSettings {
        var copy = self
        copy.pageCount = min(max(pageCount, 1), Comics.maxPages)
        copy.readyByHour = min(max(readyByHour, 0), 23)
        return copy
    }
}

/// How far last night's (or this morning's) comic got, kept on the phone.
public struct NightlyComicState: Codable, Equatable, Sendable {
    /// The premise of the last nightly comic (his or the one she wrote), so the next night can follow on.
    public var lastPremise: String?
    public var currentComicID: UUID?
    /// When the current or last attempt's night started (midnight).
    public var windowStart: Date?
    public var lastFinishedAt: Date?
    public var unfinishedReason: NightlyComic.UnfinishedReason?
    public var readyNoticePosted: Bool
    public var unfinishedNoticePosted: Bool

    public init(lastPremise: String? = nil, currentComicID: UUID? = nil, windowStart: Date? = nil,
                lastFinishedAt: Date? = nil, unfinishedReason: NightlyComic.UnfinishedReason? = nil,
                readyNoticePosted: Bool = false, unfinishedNoticePosted: Bool = false) {
        self.lastPremise = lastPremise
        self.currentComicID = currentComicID
        self.windowStart = windowStart
        self.lastFinishedAt = lastFinishedAt
        self.unfinishedReason = unfinishedReason
        self.readyNoticePosted = readyNoticePosted
        self.unfinishedNoticePosted = unfinishedNoticePosted
    }

    /// A comic finished in the night that started at `windowStart` (up to the next midnight).
    public func finished(in windowStart: Date, calendar: Calendar) -> Bool {
        guard let lastFinishedAt else { return false }
        guard let next = calendar.date(byAdding: .day, value: 1, to: windowStart) else { return false }
        return lastFinishedAt >= windowStart && lastFinishedAt < next
    }
}

/// Overnight comic: when to run, what to tell the chat model, and how to tell if a comic is complete.
/// The app schedules a background processing task (phone plugged in, no network) and reuses the
/// existing comic write/draw pipeline; this type is the pure logic, so it can be tested off the phone.
public enum NightlyComic {
    /// Exact identifier, listed in Info.plist and registered at launch.
    public static let identifier = "com.grahamdeno.hope.nightly-comic"
    public static let defaultPageCount = 15
    public static let defaultReadyByHour = 7
    /// Cap on panels per page for a nightly comic, so 15 pages can finish overnight.
    public static let maxPanelsPerPage = 4
    /// Measured from the wai17 832×1216 smoke test: 65.5 s at 20 steps. Comics use 24 steps, so
    /// about 80 s per panel (cover included) on the same class of phone.
    public static let estimatedSecondsPerPanel = 80
    /// Rough time for the chat model to write one page of the script, including a retry.
    public static let estimatedSecondsPerPageWrite = 40

    public enum UnfinishedReason: String, Codable, Sendable, Equatable {
        case noCharger, outOfTime, tooHot, missingModel
    }

    public enum ThermalBand: String, Sendable, Equatable {
        case nominal, fair, serious, critical
        public var shouldPause: Bool { self == .serious || self == .critical }
    }

    public enum Decision: Equatable, Sendable {
        /// Start a new comic for this night's window.
        case start
        /// Pick up the comic already in progress (finished pages are kept).
        case resume(UUID)
        /// Don't run now; try again later (or when he opens the app).
        case wait(UnfinishedReason)
        /// Nothing to do (off, already finished tonight, or outside the window for a new start).
        case skip
    }

    public struct Window: Equatable, Sendable {
        /// Midnight at the start of the night's work (the morning's `startOfDay` if we're before
        /// `readyBy`, otherwise the coming midnight).
        public var start: Date
        public var readyBy: Date
        public init(start: Date, readyBy: Date) {
            self.start = start
            self.readyBy = readyBy
        }

        public func contains(_ date: Date) -> Bool { date >= start && date < readyBy }
    }

    /// The work window around `now`: midnight until the ready-by hour that morning, or the next
    /// midnight until the following morning if that hour has already passed.
    public static func workWindow(now: Date, calendar: Calendar, readyByHour: Int) -> Window {
        let hour = min(max(readyByHour, 0), 23)
        let today = calendar.startOfDay(for: now)
        let readyByToday = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: today) ?? today
        if now < readyByToday {
            return Window(start: today, readyBy: readyByToday)
        }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(24 * 3600)
        let readyByTomorrow = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: tomorrow) ?? tomorrow
        return Window(start: tomorrow, readyBy: readyByTomorrow)
    }

    /// When the system should first be asked to run (plugged in, no network). Around midnight, or
    /// immediately if we're already in this morning's window.
    public static func nextBeginDate(now: Date, calendar: Calendar, readyByHour: Int) -> Date {
        let window = workWindow(now: now, calendar: calendar, readyByHour: readyByHour)
        if now < window.start { return window.start }
        return now
    }

    /// Whether a comic started at `windowStart` still belongs to an open attempt (until the next midnight).
    public static func isOpenAttempt(windowStart: Date, now: Date, calendar: Calendar) -> Bool {
        guard let next = calendar.date(byAdding: .day, value: 1, to: windowStart) else { return false }
        return now >= windowStart && now < next
    }

    /// Whether to start, resume, wait, or skip, given the phone's state. `finishNow` is a tap in
    /// the app: it may resume on battery after the ready-by hour, and never starts a second comic.
    public static func decide(settings: NightlyComicSettings, state: NightlyComicState, now: Date,
                              calendar: Calendar, charging: Bool, thermal: ThermalBand,
                              chatReady: Bool, pictureReady: Bool, finishNow: Bool = false) -> Decision {
        let settings = settings.normalized
        guard settings.enabled else { return .skip }
        let window = workWindow(now: now, calendar: calendar, readyByHour: settings.readyByHour)
        let inWindow = window.contains(now)

        // An unfinished comic from last night is always picked up first; a finished one is skipped
        // for the rest of that day.
        if let id = state.currentComicID {
            let open = state.windowStart.map { isOpenAttempt(windowStart: $0, now: now, calendar: calendar) } ?? true
            let alreadyDone = state.windowStart.map { state.finished(in: $0, calendar: calendar) } ?? false
            if open && !alreadyDone {
                if let wait = blocked(charging: charging, thermal: thermal, chatReady: chatReady,
                                      pictureReady: pictureReady, finishNow: finishNow) { return .wait(wait) }
                return .resume(id)
            }
        }
        if inWindow, state.finished(in: window.start, calendar: calendar) { return .skip }
        // A new comic only starts in the midnight-to-ready-by window, never from Finish now.
        guard inWindow else { return .skip }
        if let wait = blocked(charging: charging, thermal: thermal, chatReady: chatReady,
                              pictureReady: pictureReady, finishNow: finishNow) { return .wait(wait) }
        return .start
    }

    /// Conditions that stop background work. `finishNow` may run on battery; heat and missing models
    /// still wait, so a "Finish now" tap doesn't run the phone too hot.
    public static func blocked(charging: Bool, thermal: ThermalBand, chatReady: Bool, pictureReady: Bool,
                               finishNow: Bool) -> UnfinishedReason? {
        if !chatReady || !pictureReady { return .missingModel }
        if thermal.shouldPause { return .tooHot }
        if !charging, !finishNow { return .noCharger }
        return nil
    }

    /// After the ready-by hour, an unfinished comic should tell him once and offer Finish now.
    public static func shouldPostUnfinished(settings: NightlyComicSettings, state: NightlyComicState,
                                            now: Date, calendar: Calendar) -> Bool {
        let settings = settings.normalized
        guard settings.enabled, !state.unfinishedNoticePosted else { return false }
        guard let start = state.windowStart, state.currentComicID != nil else { return false }
        guard !state.finished(in: start, calendar: calendar) else { return false }
        let readyBy = calendar.date(bySettingHour: settings.readyByHour, minute: 0, second: 0, of: start) ?? start
        return now >= readyBy
    }

    public static func pauseReason(charging: Bool, thermal: ThermalBand) -> UnfinishedReason? {
        if !charging { return .noCharger }
        if thermal.shouldPause { return .tooHot }
        return nil
    }

    public static func capPanels(_ count: Int) -> Int { min(max(count, 1), maxPanelsPerPage) }

    /// Write time plus one cover and `pageCount` pages of up to `maxPanelsPerPage` panels.
    public static func estimatedDuration(pageCount: Int) -> TimeInterval {
        let pages = min(max(pageCount, 1), Comics.maxPages)
        let pictures = pages * maxPanelsPerPage + 1
        return TimeInterval(pages * estimatedSecondsPerPageWrite + pictures * estimatedSecondsPerPanel)
    }

    public static func durationLabel(pageCount: Int) -> String {
        let hours = estimatedDuration(pageCount: pageCount) / 3600
        let low = max(1, Int(hours.rounded(.down)))
        let high = max(low + 1, Int((hours + 0.51).rounded(.up)))
        if low == high { return "About \(low) hour\(low == 1 ? "" : "s")" }
        return "About \(low) to \(high) hours"
    }

    // MARK: Premise

    /// The instruction for the on-device chat model. Wording stays general; the inputs are his.
    public static func premiseInstruction(lastPremise: String?, liked: [String], conversation: String,
                                          memories: [String]) -> String {
        func block(_ title: String, _ body: String) -> String {
            let clean = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? "" : "\(title):\n\(clean)\n"
        }
        let likedLines = likedBrief(liked)
        let memoryLines = likedBrief(memories, limit: 8, maxChars: 500)
        return """
        You're writing the premise for tonight's adult comic with him. Everyone in it is an adult over 18. \
        Never include anyone under 18, and never mention or show his children or anyone's children.
        \(block("The last comic's premise", lastPremise ?? ""))\
        \(block("Pictures he liked, in short (settings, looks and mood to follow, not to copy)", likedLines))\
        \(block("A short recap of the recent conversation", conversation))\
        \(block("Memories that may matter", memoryLines))\
        Write one new premise of two or three sentences that follows on from the last comic when there is one, \
        informed by the pictures he liked and the recent conversation. If there is no last comic, start a fresh \
        story that fits the conversation and memories. Reply with only the premise, no title and no other labels.
        """
    }

    /// Takes the model's reply down to a single premise (strips a leading label if it added one).
    public static func parsePremise(_ text: String) -> String {
        var line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["PREMISE:", "Premise:", "STORY:", "Story:"] {
            if line.lowercased().hasPrefix(prefix.lowercased()) {
                line = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // Keep it short: first four paragraphs at most, a few hundred words.
        let paragraphs = line.split(separator: "\n", omittingEmptySubsequences: true).prefix(4)
        var clean = paragraphs.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.count > 800 { clean = String(clean.prefix(800)).trimmingCharacters(in: .whitespaces) }
        return clean
    }

    /// Last few chat lines, shortened, for the premise prompt. `role` is "user" or "assistant".
    public static func conversationBrief(messages: [(role: String, text: String)], limit: Int = 8,
                                         maxChars: Int = 800) -> String {
        let rows = messages.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.suffix(limit)
        var lines: [String] = []
        var total = 0
        for row in rows {
            let who = row.role == "user" ? "He" : "She"
            var text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count > 160 { text = String(text.prefix(157)) + "…" }
            let line = "\(who): \(text)"
            if total + line.count + 1 > maxChars { break }
            lines.append(line)
            total += line.count + 1
        }
        return lines.joined(separator: "\n")
    }

    public static func likedBrief(_ items: [String], limit: Int = 6, maxChars: Int = 600) -> String {
        var lines: [String] = []
        var total = 0
        for raw in items where !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if lines.count >= limit { break }
            var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count > 120 { text = String(text.prefix(117)) + "…" }
            if total + text.count + 1 > maxChars { break }
            lines.append(text)
            total += text.count + 1
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Completeness

    /// Every expected page is present, every panel has its text, the cover is drawn, and every
    /// written panel has a picture (or a note that it was refused).
    public static func isComplete(pages: [Comics.Page], coverDrawn: Bool, expectedPages: Int) -> Bool {
        let expected = min(max(expectedPages, 1), Comics.maxPages)
        guard pages.count >= expected else { return false }
        guard coverDrawn else { return false }
        guard Comics.unwrittenPages(pages).isEmpty else { return false }
        return ComicNext.action(pages: pages, coverDrawn: coverDrawn) == .nothing
    }

    public static func readyNotice() -> String { BackgroundPolicy.readyNotice(.comic) }

    public static func unfinishedNotice(_ reason: UnfinishedReason) -> String {
        // Never says what is in the comic. "Finish now" is offered in the app, not in the banner.
        switch reason {
        case .noCharger: "Your comic isn't finished yet"
        case .outOfTime: "Your comic isn't finished yet"
        case .tooHot: "Your comic isn't finished yet"
        case .missingModel: "Your comic isn't finished yet"
        }
    }

    public static func unfinishedReasonLabel(_ reason: UnfinishedReason) -> String {
        switch reason {
        case .noCharger: "The phone wasn't plugged in, so it stopped. Plug it in and tap Finish now, or leave it charging tonight."
        case .outOfTime: "It ran out of time before morning. Tap Finish now to keep going."
        case .tooHot: "The phone got too warm, so it paused. Tap Finish now when it's cooler, or leave it charging tonight."
        case .missingModel: "A model it needs isn't on this phone. Download it, then tap Finish now."
        }
    }
}

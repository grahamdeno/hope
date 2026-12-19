import BackgroundTasks
import Foundation
import HopeCore
import SwiftData
import SwiftUI
import UIKit

/// Her overnight look back at the day (his request), kept in UserDefaults: the switch, how far she has
/// read, and the last night's result. No chat text is stored here.
enum DayReviewStore {
    private static let defaults = UserDefaults.standard

    /// On by default.
    static var enabled: Bool {
        get { defaults.object(forKey: "dayReview.enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "dayReview.enabled") }
    }

    /// The newest message she has already looked back on.
    static var reviewedThrough: Date? {
        get { defaults.object(forKey: "dayReview.reviewedThrough") as? Date }
        set { defaults.set(newValue, forKey: "dayReview.reviewedThrough") }
    }

    /// When the last review finished (any outcome but stopped or a failed load).
    static var lastRunAt: Date? {
        get { defaults.object(forKey: "dayReview.lastRunAt") as? Date }
        set { defaults.set(newValue, forKey: "dayReview.lastRunAt") }
    }

    /// Notes kept by the last review.
    static var lastNoted: Int {
        get { defaults.integer(forKey: "dayReview.lastNoted") }
        set { defaults.set(newValue, forKey: "dayReview.lastNoted") }
    }

    /// One plain line for her memory page.
    static var statusLine: String {
        guard let lastRunAt else { return "She looks back while your phone charges at night." }
        let when = lastRunAt.formatted(.relative(presentation: .named))
        switch lastNoted {
        case 0: return "Last look back \(when): nothing new."
        case 1: return "Last look back \(when): 1 new note."
        default: return "Last look back \(when): \(lastNoted) new notes."
        }
    }
}

/// Schedules her overnight review (plugged in, no network, from 1 AM, before her morning message) and
/// starts it when iOS grants the time, from Night mode, or when he opens Hope on the charger at night.
/// It runs as her own background work in `ChatController`, so only her chat model is loaded and it
/// never runs beside a reply, a photo, a comic or reading aloud. Anything he starts stops it, and it
/// carries on from the last part it finished.
@MainActor
final class DayReviewScheduler {
    static let shared = DayReviewScheduler()
    static let identifier = "com.grahamdeno.hope.day-review"

    private var container: ModelContainer?
    private var chat: ChatController?
    private var modelStore: ModelStore?
    private var settings: AppSettings?
    private var processing: BGProcessingTask?
    private var registered = false
    private(set) var running = false

    /// Must run during launch, before the system delivers a task.
    static func register() { shared.registerIfNeeded() }

    private func registerIfNeeded() {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: nil) { task in
            guard let task = task as? BGProcessingTask else { return }
            Task { @MainActor in DayReviewScheduler.shared.handle(task) }
        }
    }

    func attach(container: ModelContainer, chat: ChatController, modelStore: ModelStore, settings: AppSettings) {
        self.container = container
        self.chat = chat
        self.modelStore = modelStore
        self.settings = settings
        schedule()
        if let processing { handle(processing) }
    }

    // MARK: Schedule

    /// Asks iOS for time from 1 AM (or in 30 minutes, after a stop), only while charging. No network.
    func schedule(soon: Bool = false) {
        registerIfNeeded()
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
        guard DayReviewStore.enabled else { return }
        let request = BGProcessingTaskRequest(identifier: Self.identifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        request.earliestBeginDate = soon ? Date().addingTimeInterval(30 * 60) : DayReview.nextBegin(now: Date())
        do { try BGTaskScheduler.shared.submit(request) } catch {
            // The Simulator refuses this; Night mode and the open-app path still run it.
        }
    }

    // MARK: Entry points

    func appBecameActive(chat: ChatController, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        attach(container: context.container, chat: chat, modelStore: modelStore, settings: settings)
        // Opened on the charger in the night window and tonight's look back hasn't happened yet.
        if DayReview.inNightWindow(Date()) { _ = tryStart(automatic: true) }
    }

    func appGoingToBackground() { schedule() }

    /// Night mode's tick (its own pause rules already apply).
    func nightTick() {
        if DayReview.inNightWindow(Date()) { _ = tryStart(automatic: true) }
    }

    /// His tap on Look back now: any time, charger or not (it loads her chat model if it isn't).
    @discardableResult
    func reviewNow(chat: ChatController, context: ModelContext, modelStore: ModelStore, settings: AppSettings) -> Bool {
        attach(container: context.container, chat: chat, modelStore: modelStore, settings: settings)
        return tryStart(automatic: false)
    }

    // MARK: Running

    /// Done tonight already (a stopped run or a failed load doesn't count).
    private var doneTonight: Bool {
        guard let last = DayReviewStore.lastRunAt else { return false }
        return Date().timeIntervalSince(last) < 12 * 3600
    }

    private func tryStart(automatic: Bool) -> Bool {
        guard !running, let container, let chat, let modelStore, let settings else { return false }
        if automatic {
            guard DayReviewStore.enabled, !doneTonight, ModelStore.isCharging, ModelStore.currentHeat < .serious,
                  modelStore.modelURL != nil, !AudioPrep.shared.isRunning else { return false }
        }
        let started = chat.startDayReview(context: ModelContext(container), modelStore: modelStore, settings: settings) { [weak self] outcome in
            self?.finished(outcome)
        }
        if started { running = true }
        return started
    }

    private func finished(_ outcome: ChatController.DayReviewOutcome) {
        running = false
        switch outcome {
        case .nothingNew:
            DayReviewStore.lastRunAt = Date()
            DayReviewStore.lastNoted = 0
        case .noted(let count):
            DayReviewStore.lastRunAt = Date()
            DayReviewStore.lastNoted = count
        case .stopped, .couldNotLoad:
            break
        }
        let again = outcome == .stopped || outcome == .couldNotLoad
        finishProcessing(success: !again)
        schedule(soon: again)
    }

    // MARK: Background task

    private func handle(_ task: BGProcessingTask) {
        processing = task
        task.expirationHandler = {
            // The task must be closed as soon as iOS asks, or iOS ends Hope (with any comic running in it).
            // A running review is stopped and closes it from `finished`; otherwise it's closed here.
            Task { @MainActor in
                let scheduler = DayReviewScheduler.shared
                if scheduler.running {
                    scheduler.chat?.stopBackgroundWork()
                    try? await Task.sleep(for: .seconds(2))
                }
                if scheduler.processing === task { scheduler.finishProcessing(success: false) }
            }
        }
        // RootView has not attached yet; handle() is called again from attach.
        guard container != nil, chat != nil, modelStore != nil, settings != nil else { return }
        if running { return }
        if !tryStart(automatic: true) {
            // Already done tonight: nothing to do until tomorrow. Busy or warm: try again shortly.
            let later = !doneTonight && DayReviewStore.enabled
            finishProcessing(success: !later)
            schedule(soon: later)
        }
    }

    private func finishProcessing(success: Bool) {
        processing?.setTaskCompleted(success: success)
        processing = nil
    }
}

/// Her memory page's overnight switch, last result and Look back now.
struct DayReviewSection: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    @State private var enabled = DayReviewStore.enabled
    @State private var note: String?

    var body: some View {
        Section {
            Toggle("Look back at our day overnight", isOn: $enabled)
            if enabled {
                Button(chat.isReviewingDay ? "Looking back…" : "Look back now") {
                    let started = DayReviewScheduler.shared.reviewNow(chat: chat, context: context, modelStore: modelStore, settings: settings)
                    note = started ? nil : "She's busy right now. Try again in a minute."
                }
                .disabled(chat.isReviewingDay)
            }
        } footer: {
            Text(note ?? (enabled ? DayReviewStore.statusLine + " Only on the charger, one model at a time." : "Off. She still notes things as you talk."))
                .sheetNote()
        }
        .onChange(of: enabled) { _, on in
            DayReviewStore.enabled = on
            DayReviewScheduler.shared.schedule()
        }
    }
}

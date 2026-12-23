import BackgroundTasks
import Foundation
import HopeCore
import Observation
import SwiftUI
import UIKit

/// Night mode (t269u). iOS gives an app only a short time once he leaves it, and won't let the
/// picture model run with Hope closed, so overnight jobs (the nightly comic and anything queued) die
/// when he leaves. Night mode is the way that works: Hope stays open and in front on the charger,
/// with a near-black, very dim screen and the auto-lock off, and the queued jobs and the nightly
/// comic run one after another as they would with Hope open.
///
/// - Pauses (via the Jobs board) when the phone is too warm, or under 20% battery off the charger;
///   picks up again when it cools or is plugged in. Rules: `HopeCore.NightMode`.
/// - Ends on its own in the morning (default 7 AM, his setting), or once the queue is empty and the
///   nightly comic is done, then turns the auto-lock back on and puts the brightness back.
/// - Tap shows the controls; swipe down or Done ends it.
/// - The screen never names a job (it may be seen across the room): only a clock, a count, progress.
/// - Pressing the side button or leaving Hope still sends it to the background, where jobs pause
///   the usual way ("Resumes when you open Hope"); night mode stays up for when he's back.
@Observable
@MainActor
final class NightModeController {
    static let shared = NightModeController()

    static let endHourKey = "nightModeEndHour"
    nonisolated static var endHour: Int {
        get { (UserDefaults.standard.object(forKey: endHourKey) as? Int).map { min(max($0, 0), 23) } ?? NightMode.defaultEndHour }
        set { UserDefaults.standard.set(min(max(newValue, 0), 23), forKey: endHourKey) }
    }

    private(set) var isActive = false
    private(set) var startedAt: Date?
    private(set) var endsAt: Date?
    /// Why the jobs are paused right now, if they are.
    private(set) var paused: NightMode.PauseReason?
    private(set) var phone = NightMode.Phone(charging: true, batteryLevel: nil, thermal: .nominal)
    private(set) var work = NightMode.Work(runnableJobs: 0, nightlyPending: false)
    private(set) var nightlyWaitingForMidnight = false
    /// The last time it ended, and why (shown on the Jobs screen).
    private(set) var lastEnded: String?

    /// Night mode's own pause rules replace the charger check for the nightly comic while it's up.
    var allowsWork: Bool { isActive && paused == nil }

    /// Jobs night mode paused (not ones he paused himself), resumed when it picks up or ends.
    @ObservationIgnored private var pausedByNight: Set<UUID> = []
    @ObservationIgnored private var savedBrightness: CGFloat?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var window: UIWindow?

    /// Set by the chat screen (it has the models and data): starts the comics saved for tonight.
    @ObservationIgnored var onStart: (@MainActor () -> Void)?

    private init() {}

    // MARK: Start / end

    func start() {
        guard !isActive else { showWindow(); return }
        onStart?()
        AudioPrep.shared.planLibrary()
        let now = Date()
        isActive = true
        startedAt = now
        endsAt = NightMode.endDate(startedAt: now, endHour: Self.endHour, calendar: .current)
        lastEnded = nil
        UIDevice.current.isBatteryMonitoringEnabled = true
        applyScreen()
        observe()
        showWindow()
        tick()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self, self.isActive else { return }
                self.tick()
            }
        }
    }

    func end(_ reason: NightMode.EndReason? = nil) {
        guard isActive else { return }
        isActive = false
        ticker?.cancel()
        ticker = nil
        resumePausedJobs()
        paused = nil
        UIApplication.shared.isIdleTimerDisabled = false
        restoreBrightness()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        hideWindow()
        lastEnded = reason.map(NightMode.endedLine)
        startedAt = nil
        endsAt = nil
    }

    // MARK: Each tick

    func tick() {
        guard isActive, let startedAt, let endsAt else { return }
        let now = Date()
        phone = readPhone()
        let reason = NightMode.pauseReason(phone, current: paused)
        if reason != paused {
            paused = reason
            if reason == nil { resumePausedJobs() }
        }
        if reason != nil { pauseRunnableJobs() }
        // The nightly comic: start at midnight, or pick up where it stopped.
        if reason == nil {
            NightlyComicScheduler.shared.nightModeTick()
            // Comics saved for tonight, one at a time, once nothing else is being made.
            if !ComicJobs.shared.anyRunning { NightlyComicScheduler.shared.startTonightComic() }
        }
        let center = JobCenter.shared
        // Her look back at the day, from 1 AM, once nothing else holds her chat model.
        if reason == nil, center.running == nil { DayReviewScheduler.shared.nightTick() }
        // After an app or iOS update, the photo model is prepared again here, while he sleeps.
        let preparing = NightlyComicScheduler.shared.prepareTick(allowed: reason == nil && center.running == nil)
        // Read-aloud audio waiting to be made, once nothing else runs (Hope in front, screen dimmed).
        if reason != nil { AudioPrep.shared.stop() } else if !preparing { AudioPrep.shared.nightTick() }
        let runnable = center.board.queue.filter {
            $0.kind != .nightly && ($0.status != .paused || pausedByNight.contains($0.id))
        }.count + (preparing ? 1 : 0) + (AudioPrep.shared.hasWork ? 1 : 0) + (TonightComics.untriedCount > 0 ? 1 : 0)
        let settings = NightlyComicStore.settings
        let state = NightlyComicStore.state
        let pending = NightMode.nightlyPending(settings: settings, state: state, now: now, endsAt: endsAt,
                                               calendar: .current,
                                               blocked: NightlyComicScheduler.shared.blockedByMissingModel)
        work = NightMode.Work(runnableJobs: runnable, nightlyPending: pending)
        let comicWindow = NightlyComic.workWindow(now: now, calendar: .current, readyByHour: settings.readyByHour)
        nightlyWaitingForMidnight = pending && state.currentComicID == nil && !comicWindow.contains(now)
        if let ending = NightMode.shouldEnd(now: now, startedAt: startedAt, endsAt: endsAt, work: work) {
            end(ending)
        }
    }

    /// The running job's progress (0...1), if it says.
    var runningProgress: Double? { JobCenter.shared.running?.progress }

    private func pauseRunnableJobs() {
        let center = JobCenter.shared
        for entry in center.board.queue where entry.status != .paused && entry.kind != .download {
            pausedByNight.insert(entry.id)
            // Takes effect before the job's next step (a step already drawing finishes first).
            center.pause(entry.id)
        }
    }

    private func resumePausedJobs() {
        let center = JobCenter.shared
        for id in pausedByNight where center.board.entry(id)?.status == .paused { center.resume(id) }
        pausedByNight.removeAll()
    }

    private func readPhone() -> NightMode.Phone {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        let charging: Bool
        switch device.batteryState {
        case .charging, .full: charging = true
        case .unknown:
            #if targetEnvironment(simulator)
            charging = true
            #else
            charging = false
            #endif
        default: charging = false
        }
        let level = device.batteryLevel
        return NightMode.Phone(charging: charging, batteryLevel: level < 0 ? nil : Double(level),
                               thermal: NightlyComicScheduler.shared.thermal())
    }

    private func observe() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [UIDevice.batteryStateDidChangeNotification,
                                          UIDevice.batteryLevelDidChangeNotification,
                                          ProcessInfo.thermalStateDidChangeNotification]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { NightModeController.shared.tick() }
            })
        }
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let controller = NightModeController.shared
                guard controller.isActive else { return }
                controller.applyScreen()
                controller.tick()
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NightModeController.shared.restoreBrightness() }
        })
    }

    // MARK: Screen

    private var screen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.screen
    }

    /// No auto-lock, and the screen as dim as it goes.
    private func applyScreen() {
        UIApplication.shared.isIdleTimerDisabled = true
        guard let screen else { return }
        if savedBrightness == nil { savedBrightness = screen.brightness }
        screen.brightness = 0.02
    }

    /// A little brighter while the controls are showing.
    func controlsShown(_ shown: Bool) {
        guard isActive, let screen else { return }
        screen.brightness = shown ? 0.25 : 0.02
    }

    private func restoreBrightness() {
        guard let savedBrightness else { return }
        screen?.brightness = savedBrightness
        self.savedBrightness = nil
    }

    private func showWindow() {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let host = UIHostingController(rootView: NightModeView())
        host.view.backgroundColor = .black
        host.view.accessibilityViewIsModal = true
        let w = UIWindow(windowScene: scene)
        // Above Hope (sheets included), below the decoy window (normal + 1).
        w.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 0.5)
        w.rootViewController = host
        w.makeKeyAndVisible()
        window = w
    }

    private func hideWindow() {
        guard let w = window else { return }
        w.isHidden = true
        let scene = w.windowScene
        window = nil
        scene?.windows.first { $0 !== w && $0.windowLevel == .normal && !$0.isHidden }?.makeKey()
    }
}

/// The near-black screen: a tiny clock, one status line and a thin progress bar, moved a little
/// every minute so nothing burns in. Tap for the controls; swipe down or Done to end.
struct NightModeView: View {
    private var night: NightModeController { NightModeController.shared }
    @State private var showControls = false
    @State private var hideTask: Task<Void, Never>?
    @State private var drag: CGFloat = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TimelineView(.everyMinute) { context in
                let minute = Calendar.current.component(.minute, from: context.date)
                VStack(spacing: 8) {
                    Text(context.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 22, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.32))
                    Text(NightMode.statusLine(work: night.work, paused: night.paused,
                                              nightlyWaitingForMidnight: night.nightlyWaitingForMidnight))
                        .font(.caption2)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.22))
                    if night.paused == nil, let progress = night.runningProgress {
                        ProgressView(value: min(max(progress, 0), 1))
                            .tint(.white.opacity(0.25))
                            .frame(width: 90)
                            .opacity(0.6)
                    }
                    if NightMode.warnNotCharging(night.phone) {
                        Label("Not charging. Plug in to keep going overnight.", systemImage: "bolt.slash")
                            .font(.caption2)
                            .foregroundStyle(.orange.opacity(0.45))
                    }
                }
                .padding(.horizontal, 40)
                // Drift a little each minute against burn-in.
                .offset(x: CGFloat((minute % 7) - 3) * 6, y: CGFloat((minute % 5) - 2) * 14)
            }
            if showControls { controls }
        }
        .offset(y: max(0, drag))
        .contentShape(Rectangle())
        .onTapGesture { toggleControls() }
        .gesture(
            DragGesture(minimumDistance: 20)
                .onChanged { drag = $0.translation.height }
                .onEnded { value in
                    if value.translation.height > 120 { night.end() }
                    drag = 0
                }
        )
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .accessibilityAction(.escape) { night.end() }
    }

    private var controls: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("Night mode").font(.headline).foregroundStyle(.white.opacity(0.8))
            if let ends = night.endsAt {
                Text("Ends at \(ends.formatted(date: .omitted, time: .shortened)), or when everything is done.")
                    .font(.footnote).foregroundStyle(.white.opacity(0.6))
            }
            Text("Keep Hope open on the charger. Leaving Hope or pressing the side button pauses the jobs.")
                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.5))
            Button("Done") { night.end() }
                .buttonStyle(.borderedProminent)
                .tint(.white.opacity(0.25))
            Text("Swipe down to end").font(.caption2).foregroundStyle(.white.opacity(0.35))
        }
        .padding(30)
        .padding(.bottom, 30)
        .transition(.opacity)
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
        night.controlsShown(showControls)
        hideTask?.cancel()
        guard showControls else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.4)) { showControls = false }
            NightModeController.shared.controlsShown(false)
        }
    }
}

/// A bonus, not a promise: asks iOS for a background processing window (phone on external power, no
/// network) to carry on comics left in the queue when he left Hope. iOS decides if and when it runs,
/// usually only while the phone is idle and charging, and it can end it at any moment.
///
/// Be clear about what this can do:
/// - The Neural Engine or GPU may not be available to a background task, so the image model can
///   fail to load or run far slower. A job that can't make progress just stops and waits.
/// - It only helps while Hope is suspended in memory. If iOS closed Hope, a fresh launch does not
///   restart old jobs on its own (build 30: a stuck job must never come back every launch).
/// - Pictures are saved with complete file protection, so while the phone is locked a finished
///   picture waits to be written until it's unlocked (Storage.finishLockedWrites).
/// - Every job checkpoints: a comic keeps the pages and panels already drawn and draws only what's
///   missing next time; a photo runs again with the same seed. When the window ends, everything still
///   running is stopped cleanly (BackgroundRender.expireAll) and asked for again.
/// Chat photos and GIFs are not tried here; they wait for him to open Hope.
@MainActor
enum QueuedJobsBackgroundTask {
    private static var registered = false
    private static var held: BGProcessingTask?

    /// Must run during launch, before the system delivers a task.
    static func register() {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: NightMode.queuedJobsIdentifier, using: nil) { task in
            guard let task = task as? BGProcessingTask else { return }
            Task { @MainActor in QueuedJobsBackgroundTask.handle(task) }
        }
    }

    /// He left Hope: ask for a window if a comic is still queued (and not in night mode, which keeps
    /// Hope in front instead).
    static func scheduleIfNeeded() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: NightMode.queuedJobsIdentifier)
        guard BackgroundRender.queue.jobs.contains(where: { $0.kind == .comic }) else { return }
        let request = BGProcessingTaskRequest(identifier: NightMode.queuedJobsIdentifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        request.earliestBeginDate = Date().addingTimeInterval(NightMode.backgroundTryDelay)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Refused (the Simulator, Low Power Mode, or background refresh off): jobs resume when he's back.
        }
    }

    private static func handle(_ task: BGProcessingTask) {
        guard held == nil else { task.setTaskCompleted(success: false); return }
        held = task
        BackgroundRender.shared.holdProcessingGrant()
        task.expirationHandler = {
            Task { @MainActor in QueuedJobsBackgroundTask.expire(task) }
        }
        guard NightlyComicScheduler.shared.resumeQueuedInBackground() else {
            finish(task, success: false)
            return
        }
        Task { @MainActor in
            while held === task {
                try? await Task.sleep(for: .seconds(10))
                if held === task, !ComicJobs.shared.anyRunning {
                    finish(task, success: !BackgroundRender.queue.jobs.contains { $0.kind == .comic })
                }
            }
        }
    }

    private static func expire(_ task: BGProcessingTask) {
        guard held === task else { return }
        // iOS wants the time back: stop everything cleanly, checkpointed, and ask again later.
        BackgroundRender.shared.expireAll()
        finish(task, success: false)
    }

    private static func finish(_ task: BGProcessingTask, success: Bool) {
        guard held === task else { return }
        held = nil
        BackgroundRender.shared.releaseProcessingGrant()
        task.setTaskCompleted(success: success)
        if UIApplication.shared.applicationState == .background { scheduleIfNeeded() }
    }
}

/// Start button and end-hour setting, used on the Jobs screen and in Settings.
struct NightModeStartSection: View {
    var showsFooter = true
    @State private var endHour = NightModeController.endHour
    private var night: NightModeController { NightModeController.shared }

    var body: some View {
        Section {
            Button {
                night.start()
            } label: {
                Label(night.isActive ? "Night mode is on" : "Start Night mode", systemImage: "moon.zzz")
            }
            Stepper("Ends at \(Self.hourLabel(endHour))", value: $endHour, in: 0...23)
                .onChange(of: endHour) { NightModeController.endHour = endHour }
            if let last = night.lastEnded {
                Text(last).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Overnight jobs")
        } footer: {
            if showsFooter { Text(NightMode.settingsFooter) }
        }
        .onAppear { endHour = NightModeController.endHour }
    }

    static func hourLabel(_ h: Int) -> String {
        var c = DateComponents()
        c.hour = h
        let date = Calendar.current.date(from: c) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}

/// In the chat, in the evening on the charger, when something is saved for tonight (design review 2, N9):
/// "3 things for tonight · Start Night mode", one tap. In-app only, never a notification.
struct NightModeOffer: View {
    private var night: NightModeController { NightModeController.shared }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let waiting = TonightComics.count + TonightStories.shared.count
            if !night.isActive, waiting > 0, Self.isEvening(timeline.date), Self.onCharger {
                Button {
                    night.start()
                } label: {
                    Label("\(waiting) \(waiting == 1 ? "thing" : "things") for tonight · Start Night mode", systemImage: "moon.zzz")
                        .font(.caption)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background(Theme.surfaceRaised, in: .capsule)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .onAppear { UIDevice.current.isBatteryMonitoringEnabled = true }
    }

    /// From 8 PM until Night mode's own end hour.
    static func isEvening(_ date: Date) -> Bool {
        let hour = Calendar.current.component(.hour, from: date)
        return hour >= 20 || hour < NightModeController.endHour
    }

    static var onCharger: Bool {
        [.charging, .full].contains(UIDevice.current.batteryState)
    }
}

import BackgroundTasks
import Foundation
import HopeCore
import SwiftData
import UIKit

/// Her good-morning message (his request, 2026-12-10). On the charger overnight, in a background
/// processing window from three hours before his wake time (after the overnight memory review), she
/// writes one text with her chat model, lets it go, then draws one photo with his current photo model,
/// which is checked as an adult like every photo of her. Opening Hope in his morning puts it in the
/// chat at once: no model loads then, so no warm-up. One model at a time, charger only, never on a hot
/// phone. Rules in HopeCore `MorningMessage`; settings in She writes first.
@MainActor
final class MorningPrep {
    static let shared = MorningPrep()

    // MARK: Kept on the phone (UserDefaults, like her prepared call message)

    static var settings: MorningMessage.Settings {
        get {
            UserDefaults.standard.data(forKey: "morningSettings")
                .flatMap { try? JSONDecoder().decode(MorningMessage.Settings.self, from: $0) }?.normalized
                ?? MorningMessage.Settings()
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue.normalized), forKey: "morningSettings") }
    }

    static var ready: MorningMessage.Ready? {
        get {
            UserDefaults.standard.data(forKey: "morningReady")
                .flatMap { try? JSONDecoder().decode(MorningMessage.Ready.self, from: $0) }
        }
        set {
            if let newValue {
                UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "morningReady")
            } else {
                UserDefaults.standard.removeObject(forKey: "morningReady")
            }
        }
    }

    /// The last morning (yyyy-MM-dd) whose message went into the chat.
    static var delivered: String? {
        get { UserDefaults.standard.string(forKey: "morningDelivered") }
        set { UserDefaults.standard.set(newValue, forKey: "morningDelivered") }
    }

    private var container: ModelContainer?
    private var chat: ChatController?
    private var modelStore: ModelStore?
    private var appSettings: AppSettings?
    private var processing: BGProcessingTask?
    private var work: Task<Void, Never>?
    private var registered = false

    // MARK: Background task

    /// Must run during launch, before the system delivers a task.
    static func register() { shared.registerIfNeeded() }

    private func registerIfNeeded() {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: MorningMessage.identifier, using: nil) { task in
            guard let task = task as? BGProcessingTask else { return }
            Task { @MainActor in MorningPrep.shared.handle(task) }
        }
    }

    /// ChatView hands over what the work needs (also on a start straight into the background).
    func attach(container: ModelContainer, chat: ChatController, modelStore: ModelStore, settings: AppSettings) {
        self.container = container
        self.chat = chat
        self.modelStore = modelStore
        self.appSettings = settings
        if let processing, work == nil { run(processing) }
    }

    /// Asks iOS for the overnight window: plugged in, no network needed (weather is used only if
    /// there is a signal), from three hours before his wake time.
    func schedule(now: Date = Date()) {
        registerIfNeeded()
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: MorningMessage.identifier)
        let settings = Self.settings
        guard settings.enabled else { return }
        let request = BGProcessingTaskRequest(identifier: MorningMessage.identifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        request.earliestBeginDate = MorningMessage.nextBeginDate(now: now, settings: settings, ready: Self.ready,
                                                                 delivered: Self.delivered)
        do { try BGTaskScheduler.shared.submit(request) } catch {
            // Refused (Simulator, Low Power Mode, Background App Refresh off): no message that morning.
        }
    }

    private func handle(_ task: BGProcessingTask) {
        guard processing == nil else { task.setTaskCompleted(success: false); return }
        processing = task
        // A start straight into the background: her models use the CPU from the first token.
        if UIApplication.shared.applicationState == .background { CIRender.inBackground = true }
        BackgroundRender.shared.holdProcessingGrant()
        task.expirationHandler = {
            Task { @MainActor in MorningPrep.shared.expire() }
        }
        // ChatView attaches a moment after a cold start; attach() then starts the run.
        guard container != nil, chat != nil, modelStore != nil, appSettings != nil else { return }
        run(task)
    }

    private func run(_ task: BGProcessingTask) {
        guard work == nil, let container, let chat, let modelStore, let appSettings else { return }
        work = Task { [weak self] in
            let context = ModelContext(container)
            var success = false
            // One step at a time (text, then photo), each asking again what's left, at most a few.
            for _ in 0..<4 {
                guard !Task.isCancelled else { break }
                let decision = MorningMessage.decide(
                    now: Date(), settings: Self.settings, ready: Self.ready, delivered: Self.delivered,
                    lastFromHim: chat.lastFromHim(context: context),
                    charging: ChatController.isCharging, hot: ModelStore.currentHeat >= .serious,
                    chatReady: modelStore.state == .ready, photoReady: modelStore.imageState == .ready)
                guard case .run(let step) = decision else {
                    if case .wait(let reason) = decision { EngineLog.add("good-morning message waits: \(reason.rawValue)") }
                    success = decision == .skip
                    break
                }
                EngineLog.add("good-morning message: \(step == .writeText ? "writing her text" : "drawing her photo") (charger, screen off)")
                // Her other background work (the memory review, a comic) holds the models: wait for it
                // a while rather than load a second model beside it.
                var ran = false
                for _ in 0..<15 {
                    if await chat.runMorningStep(step, context: context, modelStore: modelStore, settings: appSettings) {
                        ran = true
                        break
                    }
                    try? await Task.sleep(for: .seconds(60))
                    if Task.isCancelled { break }
                }
                guard ran else {
                    EngineLog.add("good-morning message waits: her other background work is still running")
                    break
                }
            }
            self?.finish(success: success)
        }
    }

    private func expire() {
        EngineLog.add("good-morning message: iOS took the background time back; the rest waits for the next window")
        chat?.stopBackgroundWork()
        work?.cancel()
        finish(success: false)
    }

    private func finish(success: Bool) {
        work = nil
        guard let task = processing else { return }
        processing = nil
        BackgroundRender.shared.releaseProcessingGrant()
        task.setTaskCompleted(success: success)
        schedule()
    }

    // MARK: In front

    /// Hope is open: in his morning her message goes into the chat; one whose morning passed is
    /// thrown away with its photo. Called when Hope comes to the front and every minute while it's open.
    func showIfDue(chat: ChatController, context: ModelContext) {
        guard UIApplication.shared.applicationState == .active, let ready = Self.ready else { return }
        let settings = Self.settings
        if MorningMessage.isExpired(ready, now: Date(), settings: settings) || !settings.enabled {
            discard(ready)
            return
        }
        guard MorningMessage.shouldShow(now: Date(), settings: settings, ready: ready) else { return }
        // Its photo was written while the phone was locked: give it complete protection first.
        Storage.finishLockedWrites()
        chat.deliverMorning(ready, context: context)
        Self.delivered = ready.day
        Self.ready = nil
        InitiativeNotifications.clearBadge()
        EngineLog.add("good-morning message shown\(ready.imageFileName == nil ? " (text only)" : " with her photo")")
        schedule()
    }

    private func discard(_ ready: MorningMessage.Ready) {
        if let name = ready.imageFileName {
            try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name))
        }
        Self.ready = nil
        EngineLog.add("good-morning message for \(ready.day) wasn't opened that morning, so it was let go")
    }
}

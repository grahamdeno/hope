import BackgroundTasks
import Foundation
import HopeCore
import SwiftData
import UIKit

/// Settings and progress for the overnight comic, kept on the phone.
enum NightlyComicStore {
    static var settings: NightlyComicSettings {
        get {
            UserDefaults.standard.data(forKey: "nightlyComicSettings")
                .flatMap { try? JSONDecoder().decode(NightlyComicSettings.self, from: $0) }?
                .normalized
                ?? NightlyComicSettings()
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue.normalized), forKey: "nightlyComicSettings")
        }
    }

    static var state: NightlyComicState {
        get {
            UserDefaults.standard.data(forKey: "nightlyComicState")
                .flatMap { try? JSONDecoder().decode(NightlyComicState.self, from: $0) }
                ?? NightlyComicState()
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "nightlyComicState") }
    }
}

/// Schedules the overnight comic (plugged in, no network) and starts or resumes it when iOS grants
/// time, when he leaves the app in the night window, or when he opens it / taps Finish now.
/// The Simulator cannot run the processing task; the same start/resume path is used as a fallback.
@MainActor
final class NightlyComicScheduler {
    static let shared = NightlyComicScheduler()

    private var container: ModelContainer?
    private var chat: ChatController?
    private var modelStore: ModelStore?
    private var appSettings: AppSettings?
    private var processing: BGProcessingTask?
    private var registered = false
    /// Set when we cancelled because iOS took the time back, so jobEnded can keep the queue.
    private var expired = false
    private var starting = false

    // MARK: Prepare the photo model for this phone (change 2 of the loading and heat review)

    private var prepTask: Task<Void, Never>?

    /// Night mode, each tick: when the photo model (or one of its shape packs) needs iOS's long
    /// prepare again, after an app or iOS update or after its prepared copy was removed, it draws
    /// one tiny hidden picture so tomorrow's first photo doesn't wait for it. One folder at a time,
    /// only when `allowed` (charging, cool, no other job running). True while one is pending or
    /// running, so Night mode doesn't end before it is done.
    func prepareTick(allowed: Bool) -> Bool {
        if prepTask != nil { return true }
        guard let chat, let modelStore, let folder = chat.folderNeedingPrepare(modelStore: modelStore) else { return false }
        guard allowed, !chat.isBusy, !StoryWriting.isOn, !ImageEngine.shared.activity.isBusy,
              !ComicJobs.shared.anyRunning else { return true }
        prepTask = Task { [weak self] in
            await chat.prepareForThisPhone(folder: folder, modelStore: modelStore)
            self?.prepTask = nil
        }
        return true
    }

    /// Must run during launch, before the system delivers a task.
    static func register() { shared.registerIfNeeded() }

    private func registerIfNeeded() {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: NightlyComic.identifier, using: nil) { task in
            guard let task = task as? BGProcessingTask else { return }
            Task { @MainActor in NightlyComicScheduler.shared.handle(task) }
        }
    }

    func attach(container: ModelContainer, chat: ChatController, modelStore: ModelStore, settings: AppSettings) {
        self.container = container
        self.chat = chat
        self.modelStore = modelStore
        self.appSettings = settings
        schedule()
        if let processing { handle(processing) }
    }

    // MARK: Schedule

    /// Asks iOS to wake Hope around midnight, only while the phone is charging. No network.
    func schedule(now: Date = Date(), soon: Bool = false) {
        registerIfNeeded()
        let settings = NightlyComicStore.settings
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: NightlyComic.identifier)
        guard settings.enabled else { return }
        let request = BGProcessingTaskRequest(identifier: NightlyComic.identifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        if soon {
            request.earliestBeginDate = now.addingTimeInterval(60)
        } else {
            request.earliestBeginDate = NightlyComic.nextBeginDate(now: now, calendar: .current,
                                                                  readyByHour: settings.readyByHour)
        }
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // The Simulator refuses this; the in-app fallback still runs.
        }
    }

    // MARK: Phone state

    func isCharging() -> Bool {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        switch device.batteryState {
        case .charging, .full: return true
        case .unknown:
            // The Simulator often has no battery state; assume plugged in so the fallback can be tried.
            #if targetEnvironment(simulator)
            return true
            #else
            return false
            #endif
        default: return false
        }
    }

    func thermal() -> NightlyComic.ThermalBand {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .fair
        }
    }

    func pauseReason() -> NightlyComic.UnfinishedReason? {
        // Night mode (t269u): its own rules apply while its screen is up (heat, or under 20% off the charger).
        if NightModeController.shared.isActive {
            return NightModeController.shared.paused.map(NightMode.comicReason)
        }
        return NightlyComic.pauseReason(charging: isCharging(), thermal: thermal())
    }

    /// Tonight's comic can't run because a model isn't on the phone (night mode doesn't wait for it).
    var blockedByMissingModel: Bool {
        guard let modelStore else { return false }
        return modelStore.state != .ready || modelStore.imageState != .ready
    }

    // MARK: Night mode

    /// Night mode's tick: start tonight's comic once its midnight window opens, or pick it up where
    /// it stopped. Night mode's pause rules stand in for the charger check (see considerRunning).
    func nightModeTick() {
        considerRunning(finishNow: false)
    }

    /// The bonus background processing task (QueuedJobsBackgroundTask): carry on comics left in the
    /// queue, from where they stopped. Returns true when something started.
    func resumeQueuedInBackground() -> Bool {
        guard let container, let chat, let modelStore, let appSettings else { return false }
        chat.resumeAfterBackground(context: ModelContext(container), modelStore: modelStore, settings: appSettings)
        return ComicJobs.shared.anyRunning || considerRunning(finishNow: false)
    }

    // MARK: Entry points

    func appBecameActive(chat: ChatController, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        attach(container: context.container, chat: chat, modelStore: modelStore, settings: settings)
        postUnfinishedIfNeeded()
        // Morning open, or a return mid-job: pick up if the phone will allow it (charging, cool).
        considerRunning(finishNow: false)
    }

    /// If he leaves Hope during the night window while the phone is charging, start or resume so
    /// iOS 26 continued processing can keep going (the scheduled task is the path when Hope is not open).
    func appGoingToBackground() {
        schedule()
        considerRunning(finishNow: false)
        // The bonus try for comics left in the queue (iOS may never grant it; see QueuedJobsBackgroundTask).
        QueuedJobsBackgroundTask.scheduleIfNeeded()
        // Her library's read-aloud audio: plan it now (the store is open) and ask for a window on
        // the charger with the screen off.
        AudioPrep.shared.planLibrary()
        AudioPrep.schedule()
    }

    func finishNow(comic: Comic? = nil, chat: ChatController, context: ModelContext, modelStore: ModelStore,
                   settings: AppSettings) {
        attach(container: context.container, chat: chat, modelStore: modelStore, settings: settings)
        if let comic {
            var state = NightlyComicStore.state
            state.currentComicID = comic.id
            if state.windowStart == nil { state.windowStart = Calendar.current.startOfDay(for: Date()) }
            NightlyComicStore.state = state
        }
        considerRunning(finishNow: true)
    }

    // MARK: Background task

    private func handle(_ task: BGProcessingTask) {
        // While a processing task is held, the short background time ending doesn't stop a job;
        // the task's own expiry does.
        if processing !== task { BackgroundRender.shared.holdProcessingGrant() }
        processing = task
        task.expirationHandler = {
            Task { @MainActor in NightlyComicScheduler.shared.expireProcessing() }
        }
        guard container != nil, chat != nil, modelStore != nil, appSettings != nil else {
            // RootView has not attached yet; handle() is called again from attach.
            return
        }
        // Leave the processing task open only if work started; jobEnded or expire will close it.
        // (A new comic starts in an async task, so isRunning is not yet true here.)
        if !considerRunning(finishNow: false) {
            finishProcessing(success: false)
            schedule(soon: NightlyComicStore.settings.enabled)
        }
    }


    private func expireProcessing() {
        expired = true
        if let id = NightlyComicStore.state.currentComicID,
           let container,
           let comic = (try? ModelContext(container).fetch(FetchDescriptor<Comic>(predicate: #Predicate { $0.id == id })))?.first {
            ComicJobs.shared.stop(comic)
        }
        var state = NightlyComicStore.state
        if state.unfinishedReason == nil { state.unfinishedReason = pauseReason() ?? .outOfTime }
        NightlyComicStore.state = state
        finishProcessing(success: false)
        schedule(soon: true)
    }

    private func finishProcessing(success: Bool) {
        guard let task = processing else { return }
        processing = nil
        BackgroundRender.shared.releaseProcessingGrant()
        task.setTaskCompleted(success: success)
    }

    // MARK: Start / resume

    @discardableResult
    private func considerRunning(finishNow: Bool) -> Bool {
        guard let container, let chat, let modelStore, let appSettings else { return false }
        let context = ModelContext(container)
        let decision = NightlyComic.decide(
            settings: NightlyComicStore.settings, state: NightlyComicStore.state, now: Date(), calendar: .current,
            charging: isCharging() || finishNow || NightModeController.shared.allowsWork, thermal: thermal(),
            chatReady: modelStore.state == .ready, pictureReady: modelStore.imageState == .ready,
            finishNow: finishNow
        )
        // Another comic (one saved for tonight) is being made: tonight's waits its turn, one at a time.
        let nightlyID = NightlyComicStore.state.currentComicID
        let otherComicRunning = ComicJobs.shared.anyRunning && !(nightlyID.map { ComicJobs.shared.isRunning(comicID: $0) } ?? false)
        switch decision {
        case .skip:
            return startTonightComic()
        case .wait(let reason):
            var state = NightlyComicStore.state
            state.unfinishedReason = reason
            NightlyComicStore.state = state
            postUnfinishedIfNeeded()
            schedule(soon: reason != .missingModel)
            return false
        case .resume(let id):
            if otherComicRunning { return true }
            resume(id: id, chat: chat, context: context, modelStore: modelStore, settings: appSettings)
            return true
        case .start:
            if starting || otherComicRunning { return true }
            starting = true
            Task {
                await startNew(chat: chat, context: context, modelStore: modelStore, settings: appSettings)
                NightlyComicScheduler.shared.starting = false
            }
            return true
        }
    }

    private func resume(id: UUID, chat: ChatController, context: ModelContext, modelStore: ModelStore,
                        settings: AppSettings) {
        var fetch = FetchDescriptor<Comic>(predicate: #Predicate { $0.id == id })
        fetch.fetchLimit = 1
        guard let comic = try? context.fetch(fetch).first else {
            var state = NightlyComicStore.state
            state.currentComicID = nil
            NightlyComicStore.state = state
            considerRunning(finishNow: false)
            return
        }
        if NightlyComic.isComplete(pages: comic.pages, coverDrawn: comic.coverFileName != nil,
                                   expectedPages: max(comic.pages.count, NightlyComicStore.settings.pageCount)) {
            jobEnded(id: id, produced: true, stopped: false)
            return
        }
        BackgroundRender.updateQueue { $0.touch(id) }
        if comic.pages.isEmpty {
            let prompt = comic.storyPrompt.flatMap { $0.isEmpty ? nil : $0 } ?? comic.premise
            guard !prompt.isEmpty else { return }
            ComicJobs.shared.makeFromPrompt(comic, prompt: prompt, pageCount: NightlyComicStore.settings.pageCount,
                                            herName: Relationship.current(in: context).profile.herName,
                                            chat: chat, context: context, modelStore: modelStore, settings: settings,
                                            maxPanelsPerPage: NightlyComic.maxPanelsPerPage)
        } else {
            ComicJobs.shared.writeMissing(comic, herName: Relationship.current(in: context).profile.herName,
                                          chat: chat, context: context, modelStore: modelStore, settings: settings)
        }
    }

    private func startNew(chat: ChatController, context: ModelContext, modelStore: ModelStore,
                          settings: AppSettings) async {
        guard !Task.isCancelled else { return }
        if NightlyComicStore.state.currentComicID != nil { return }
        _ = await chat.ensureLoaded(modelStore: modelStore, settings: settings)
        let pageCount = NightlyComicStore.settings.pageCount
        let last = NightlyComicStore.state.lastPremise
            ?? lastComicPremise(in: context)
        let liked = likedNotes(in: context)
        let conversation = conversationBrief(in: context)
        let memories = memoryNotes(in: context)
        let instruction = NightlyComic.premiseInstruction(lastPremise: last, liked: liked,
                                                          conversation: conversation, memories: memories)
        var premise = ""
        do {
            let reply = try await chat.studioText(instruction: instruction, maxTokens: 220,
                                                  context: context, modelStore: modelStore, settings: settings)
            premise = NightlyComic.parsePremise(reply)
        } catch {
            premise = ""
        }
        if premise.isEmpty || Comics.mentionsMinor([premise]) {
            premise = last.map { "A new chapter with the same people, following on from last time. \($0)" }
                ?? "A new story with the two of them, following the mood of recent days."
            if Comics.mentionsMinor([premise]) {
                premise = "A new story with the two of them, both adults, on a new evening."
            }
        }
        let comic = Comic(title: "", premise: premise)
        comic.storyPrompt = premise
        comic.isNightly = true
        comic.isNew = true
        context.insert(comic)
        try? context.save()
        var state = NightlyComicStore.state
        state.currentComicID = comic.id
        state.windowStart = Calendar.current.startOfDay(for: Date())
        state.lastPremise = premise
        state.unfinishedReason = nil
        state.readyNoticePosted = false
        state.unfinishedNoticePosted = false
        NightlyComicStore.state = state
        ComicJobs.shared.makeFromPrompt(comic, prompt: premise, pageCount: pageCount,
                                        herName: Relationship.current(in: context).profile.herName,
                                        chat: chat, context: context, modelStore: modelStore, settings: settings,
                                        maxPanelsPerPage: NightlyComic.maxPanelsPerPage)
    }

    func jobEnded(id: UUID, produced: Bool, stopped: Bool) {
        var state = NightlyComicStore.state
        guard state.currentComicID == id else { return }
        let wasExpired = expired
        expired = false
        guard let container else { return }
        let context = ModelContext(container)
        var fetch = FetchDescriptor<Comic>(predicate: #Predicate { $0.id == id })
        fetch.fetchLimit = 1
        let comic = try? context.fetch(fetch).first
        let complete = comic.map {
            NightlyComic.isComplete(pages: $0.pages, coverDrawn: $0.coverFileName != nil,
                                    expectedPages: max($0.pages.count, NightlyComicStore.settings.pageCount))
        } ?? false
        if produced, complete, let comic {
            if let premise = comic.storyPrompt.flatMap({ $0.isEmpty ? nil : $0 }) ?? (comic.premise.isEmpty ? nil : comic.premise) {
                state.lastPremise = premise
            }
            state.lastFinishedAt = Date()
            state.currentComicID = nil
            state.unfinishedReason = nil
            NightlyComicStore.state = state
            if !state.readyNoticePosted {
                var posted = NightlyComicStore.state
                posted.readyNoticePosted = true
                NightlyComicStore.state = posted
            }
            // Comics saved for tonight go next, in the same window.
            if !startTonightComic() { finishProcessing(success: true) }
            schedule()
            return
        }
        if stopped || wasExpired || !produced || !complete {
            if state.unfinishedReason == nil { state.unfinishedReason = pauseReason() ?? .outOfTime }
            NightlyComicStore.state = state
            BackgroundRender.updateQueue { $0.touch(id) }
            finishProcessing(success: false)
            schedule(soon: true)
            postUnfinishedIfNeeded()
        }
    }

    // MARK: Comics saved for tonight ("Draw tonight")

    /// Starts the next comic saved for tonight, when the night allows it: in Night mode (its pause
    /// rules apply), or in a background window iOS gave on the charger. Never in the day with Hope
    /// open. True when one started.
    @discardableResult
    func startTonightComic() -> Bool {
        guard let container, let chat, let modelStore, let appSettings, TonightComics.count > 0 else { return false }
        let night = NightModeController.shared.allowsWork
        // Hope in the background on the charger, in tonight's window (midnight to the ready-by hour),
        // with time from iOS (a processing window, or relaunched by one after iOS closed it).
        let inWindow = NightlyComic.workWindow(now: Date(), calendar: .current,
                                               readyByHour: NightlyComicStore.settings.readyByHour).contains(Date())
        let away = processing != nil || UIApplication.shared.applicationState == .background
        let window = away && inWindow && isCharging() && pauseReason() == nil
        guard night || window else { return false }
        let context = ModelContext(container)
        return TonightComics.startNext(herName: Relationship.current(in: context).profile.herName, chat: chat,
                                       context: context, modelStore: modelStore, settings: appSettings)
    }

    /// Any comic job ended (not set aside by the background time): the next one goes, tonight's comic
    /// or one saved for tonight. With nothing left, a background window is given back.
    func comicJobEnded() {
        guard !ComicJobs.shared.anyRunning else { return }
        if considerRunning(finishNow: false) { return }
        if processing != nil, !ComicJobs.shared.anyRunning { finishProcessing(success: true) }
    }

    private func postUnfinishedIfNeeded() {
        var state = NightlyComicStore.state
        guard NightlyComic.shouldPostUnfinished(settings: NightlyComicStore.settings, state: state,
                                                now: Date(), calendar: .current) else { return }
        // No banner: Comics already offers Finish now once this flag is set.
        state.unfinishedNoticePosted = true
        if state.unfinishedReason == nil { state.unfinishedReason = pauseReason() ?? .outOfTime }
        NightlyComicStore.state = state
    }

    // MARK: Premise inputs (on the phone only)

    private func lastComicPremise(in context: ModelContext) -> String? {
        var descriptor = FetchDescriptor<Comic>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        descriptor.fetchLimit = 8
        let comics = (try? context.fetch(descriptor)) ?? []
        for comic in comics where !comic.isImported {
            let text = comic.storyPrompt.flatMap { $0.isEmpty ? nil : $0 } ?? (comic.premise.isEmpty ? nil : comic.premise)
            if let text, !Comics.mentionsMinor([text]) { return text }
        }
        return nil
    }

    private func likedNotes(in context: ModelContext) -> [String] {
        var notes: [String] = []
        for recipe in ChatController.heartedRecipes(in: context) {
            let line = [recipe.request, recipe.scene].filter { !$0.isEmpty }.joined(separator: ", ")
            if !line.isEmpty, !Comics.mentionsMinor([line]) { notes.append(line) }
        }
        let hearted = (try? context.fetch(FetchDescriptor<Comic>(predicate: #Predicate { $0.hearted },
                                                                 sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
        for comic in hearted where !comic.isImported {
            let line = [comic.title, comic.premise].filter { !$0.isEmpty }.joined(separator: " — ")
            if !line.isEmpty, !Comics.mentionsMinor([line]) { notes.append(line) }
        }
        return notes
    }

    private func conversationBrief(in context: ModelContext) -> String {
        let relationship = Relationship.current(in: context)
        let summary = relationship.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let messages = ChatController.chatMessages(in: context)
            .filter { !$0.isSetup && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let brief = NightlyComic.conversationBrief(messages: messages.suffix(12).map { ($0.role.rawValue, $0.text) })
        if !summary.isEmpty, !Comics.mentionsMinor([summary]) {
            return [summary, brief].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return brief
    }

    private func memoryNotes(in context: ModelContext) -> [String] {
        let facts = ((try? context.fetch(FetchDescriptor<RememberedFact>())) ?? []).filter(\.kind.inMemoryBlock)
        let ranked = facts.sorted { MemoryRanking.score($0.item) > MemoryRanking.score($1.item) }
        var notes = ranked.prefix(8).map(\.text).filter { !Comics.mentionsMinor([$0]) }
        let dated = (try? context.fetch(FetchDescriptor<DatedMemory>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
        notes.append(contentsOf: dated.prefix(4).map(\.text).filter { !Comics.mentionsMinor([$0]) })
        return notes
    }
}

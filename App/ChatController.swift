import Foundation
import Observation
import SwiftData
import UIKit
import ImageIO
import CoreImage
import UniformTypeIdentifiers
import NaturalLanguage
import HopeCore

/// Drives the chat, the setup interview and memory upkeep. Everything stays on the device.
@MainActor
@Observable
final class ChatController {
    private(set) var isGenerating = false { didSet { if !isGenerating { drainSoon(); settlePhotoReservationSoon() } } }
    private(set) var isLoadingModel = false
    /// What her reply is waiting on, and since when. The chat shows the same typing dots for every
    /// stage, so this is what puts words under them (see `ChatWait`).
    private(set) var stage: (stage: ChatStage, since: Date)?
    /// The cold read of the conversation hit its no-progress limit and was stopped.
    private var readStalled = false
    /// How far the model has read the prompt of the reply being started.
    var prefill: PrefillProgress { LLMEngine.shared.prefill }
    private(set) var errorText: String?
    /// The id of the message being written right now.
    private(set) var streamingID: UUID?
    /// The reply as it streams. Only the streaming bubble reads it, so the rest of the chat
    /// does not redraw while she types. The SwiftData message is written once, at the end.
    let live = LiveReply()
    private(set) var isRendering = false { didSet { if !isRendering { drainSoon() } } }
    /// He wrote while she was busy: his messages are already in the chat, and she answers them all
    /// together as soon as she's free.
    private(set) var replyQueued = false
    /// Photos paused so she could answer him; they pick up again (same seed) once she has.
    private var pausedRenders: [(id: UUID, seed: UInt32?)] = []
    /// Renders stopped because their background time ran out; they run again when he's back.
    private var backgroundStopped: Set<UUID> = []
    private var queueEnv: (context: ModelContext, modelStore: ModelStore, settings: AppSettings)?
    /// Context for a picture queued behind the one already running (no settings; a picture doesn't need them).
    private var pictureQueueEnv: (context: ModelContext, modelStore: ModelStore)?
    private var drainScheduled = false
    /// Progress of the Studio picture being made, if any.
    private(set) var studioProgress: Double?
    private var studioToken: UUID?
    /// The Studio or comic job drawing now, remembered outside that job's task.
    private var studioJobID: UUID?
    /// True while the vision model is looking at a photo he attached.
    private(set) var isLooking = false
    /// Writing the hidden description and caption for a photo he asked for.
    private(set) var isPickingPhoto = false
    /// The camera button beside the composer (his rule): armed, his next message asks her for a photo
    /// and she answers with one. Unarmed, the chat never makes a photo (no guessing, no unasked photos).
    /// Disarms once a message is sent.
    var photoArmed = false
    /// His messages sent with the camera button armed (newest last, a few kept so Retry and queued
    /// replies still know). Kept across launches.
    private var photoAskIDs: [UUID] = (UserDefaults.standard.stringArray(forKey: "photoAskIDs") ?? []).compactMap(UUID.init(uuidString:)) {
        didSet { UserDefaults.standard.set(photoAskIDs.map(\.uuidString), forKey: "photoAskIDs") }
    }
    /// The room he picked in the chat: the scene for the conversation and her photos. Nil means
    /// "the room his message names, if any". Kept across launches.
    var selectedRoomID: UUID? = UserDefaults.standard.string(forKey: "selectedRoomID").flatMap(UUID.init(uuidString:)) {
        didSet { UserDefaults.standard.set(selectedRoomID?.uuidString, forKey: "selectedRoomID") }
    }
    /// The last reply failed; ChatView offers Retry.
    private(set) var canRetry = false
    private let vision = VisionEngine.shared
    /// Render progress (0...1) by message id, for the progress ring.
    private(set) var renderProgress: [UUID: Double] = [:]
    /// The chat photo on screen while the judge checks it. Nil when that check is off or finished.
    private(set) var photoCheck: PhotoCheck?
    private var renderTask: Task<Void, Never>?
    /// The seed the current render was asked for (nil = her saved look), so a paused one resumes alike.
    private var renderSeed: UInt32?
    private let images = ImageEngine.shared
    /// What the photo being made is doing right now, for the status row (stage, steps, time left).
    private(set) var renderInfo: RenderInfo?
    /// Who owns the chat's picture slot (see RenderSlot). A retry of the same photo replaces the attempt
    /// still running; whatever an old attempt does when it ends late is ignored, so it can't clear,
    /// fail or finish a newer attempt's state.
    private var renderSlot = RenderSlot()
    /// What the running chat photo or GIF belongs to, so a forced release can write why on the photo.
    private struct RenderRef {
        var id: UUID
        weak var message: ChatMessage?
        var context: ModelContext
        var isGIF: Bool
    }
    private var renderRef: RenderRef?
    /// The recipe of the photo being made (set by makePicture), saved with it.
    private var lastRecipe: PhotoRecipe?
    /// How the last "is he asking for a photo?" call went (Settings > Model shows it).
    private(set) var lastPhotoDecision: String?
    /// The photo the next one follows on from (set per turn in writeReply, used by sendPhoto).
    private var continuation: (from: UUID, intent: PhotoContinuity.Intent, state: SceneState)?
    /// What the photo being made shows, saved with it (set by makePicture).
    private var lastSceneState: SceneState?
    /// The hidden note on his newest message, built once per message so every prompt for that turn
    /// (reply, photo, memory, check) starts the same way.
    private var turnNoteCache: (id: UUID, note: String)?
    static let memoryBudget = ContextTrim.memoryBudget
    /// Her unprompted messages being written or drawn while the app is idle. Stopped the moment he
    /// does anything, so it never holds up the chat.
    private var backgroundTask: Task<Void, Never>?
    private(set) var lastActivity = Date()
    /// The photo and memory prompts use a short form of the chat when the chat model has just been
    /// (re)loaded: reading the whole 8192-token chat from scratch takes minutes on a phone.
    private var promptCompact = false
    private var pickTimedOut = false
    /// Memory upkeep skipped on a photo turn (so the photo isn't held up); done on the next reply.
    private var owedFacts = false
    private var owedSummary = false

    /// Tokens of chat history used when a photo prompt has to be read from scratch.
    static let compactContext = 2560
    /// Longest wait for her to pick a photo before it's stopped with Retry.
    static let pickTimeout: Double = 180
    /// Longest wait for the photo model to load (the first load of a model can take minutes while the
    /// phone prepares it for the Neural Engine) and for any one step after that.
    static let firstLoadTimeout: Double = 900
    static let loadTimeout: Double = 300
    static let stepTimeout: Double = 180
    /// A picture told to stop gets this long to return by itself; after that its slot is freed anyway
    /// (a model load or a wait that ignores cancelling can't hold up the next attempt).
    static let cancelGrace: Double = 15
    /// Longest wait for her background work or memory upkeep to let go before a picture starts.
    static let waitLimit: Double = 170

    /// A finished chat photo shown while the judge checks it. The file is the judge's copy, not the saved photo.
    struct PhotoCheck: Equatable {
        var messageID: UUID
        var fileName: String
        var choice: PhotoReviewChoice?
        /// False once the judge's answer may show anyone under 18. Keep is not offered then.
        var offerKeep: Bool
        var url: URL { Storage.imagesDirectory.appending(path: fileName) }
    }

    /// Keep holds this picture unless the judge flags anyone under 18. Let it go leaves the judge's decision.
    /// A second tap replaces the first until the check ends.
    func sayOnCheckedPhoto(_ choice: PhotoReviewChoice) {
        guard var check = photoCheck else { return }
        if choice == .keep, !check.offerKeep { return }
        check.choice = choice
        photoCheck = check
    }

    struct RenderInfo: Equatable {
        var messageID: UUID
        var firstLoad: Bool
        var startedAt = Date()
        /// When the first step came in, and how far along it was then.
        var stepsStartedAt: Date?
        var firstFraction = 0.0
        var fraction = 0.0
        var lastChange = Date()
        /// Set when the check didn't pass and a new picture is being drawn; the status bubble says so.
        var retryNote: String?
        var loading: Bool { fraction <= 0 }
        /// Seconds left, from the pace of the steps so far (nil until a few steps are done).
        var secondsLeft: Double? {
            guard let start = stepsStartedAt, fraction - firstFraction >= 0.08, fraction < 1 else { return nil }
            let pace = Date().timeIntervalSince(start) / (fraction - firstFraction)
            return pace * (1 - fraction)
        }
    }

    var isBusy: Bool { isGenerating || isRendering }

    // MARK: Picture progress (every image job shows what it's doing; see PictureProgress)

    private(set) var picturePhase: PictureProgress.Phase?
    /// The model kind and shape of the picture being drawn now (build 30): a stall after its last step
    /// sets that shape pack aside instead of blaming the photo model.
    @ObservationIgnored private var drawingShape: (kind: ImageModelSpec.Kind, shape: ImageShape)?

    /// A stall after the last step of a portrait or landscape picture: that pack falls back to square.
    private func noteFinishingStall(modelStore: ModelStore) {
        guard PictureProgress.isAfterLastStep(picturePhase), let drawn = drawingShape, drawn.shape != .square else { return }
        modelStore.shapes.pictureStalledFinishing(drawn.kind, drawn.shape)
    }
    private(set) var pictureChangedAt = Date()
    private(set) var pictureFirstLoad = false
    /// "Drawing 7/24", "Loading picture model… 1:20", or what it's waiting for. Nil when idle.
    var pictureStatus: String? {
        picturePhase.map { PictureProgress.text($0, elapsed: Date().timeIntervalSince(pictureChangedAt), firstLoad: pictureFirstLoad) }
    }

    /// Whether the next load of `kind` may be iOS's long prepare, so it gets the longer time limit.
    /// True until a picture of it has finished, and again after an app or iOS update or when a
    /// prepared copy is gone, for any of its installed shapes (each TestFlight install drops them,
    /// and the old flag alone stayed set, so a 5 to 7 minute reload was called stuck at 5 minutes).
    /// With `shape`, only the shape about to be drawn counts: a shape pack he never draws in (landscape,
    /// say) is never prepared, and it made every load say "the first time".
    func isFirstLoad(_ kind: ImageModelSpec.Kind, shape: ImageShape? = nil, modelStore: ModelStore) -> Bool {
        if !UserDefaults.standard.bool(forKey: "imageLoaded.\(kind.rawValue)") { return true }
        let base = ModelStore.imageFolder(kind)
        if let shape {
            guard let folder = modelStore.shapes.folder(kind, shape, baseFolder: base) else { return false }
            return !SpecializationRecord.isPrepared(folder: folder)
        }
        return modelStore.shapes.usable(kind, baseFolder: base)
            .compactMap { modelStore.shapes.folder(kind, $0, baseFolder: base) }
            .contains { !SpecializationRecord.isPrepared(folder: $0) }
    }

    // MARK: Prepare the photo model for this phone (Night mode, change 2)

    /// The current photo model's folder (square, or an installed shape pack) that likely needs iOS's
    /// long prepare again. Nil when none does, or the model isn't ready to draw.
    func folderNeedingPrepare(modelStore: ModelStore) -> URL? {
        guard modelStore.imageState == .ready else { return nil }
        let spec = modelStore.imageSpec
        guard ModelStore.imageFilesPresent(spec) else { return nil }
        if spec.kind == .privateModel, modelStore.privateModelNeedsUpdate { return nil }
        let base = modelStore.imageFolder
        return modelStore.shapes.usable(spec.kind, baseFolder: base)
            .compactMap { modelStore.shapes.folder(spec.kind, $0, baseFolder: base) }
            .first { SpecializationRecord.needsPrepare(folder: $0) }
    }

    /// Draws one hidden two-step still life with `folder` and throws it away. Loading the model for
    /// it is what makes iOS prepare it for this phone; the picture itself doesn't matter and is
    /// never saved or shown. A finished draw marks the folder prepared (`ImageEngine.render`); a
    /// failed one is noted so Night mode doesn't retry it on this build.
    func prepareForThisPhone(folder: URL, modelStore: ModelStore) async {
        var spec = modelStore.imageSpec
        spec.stepCount = 2
        let prompt = spec.illustrated
            ? "masterpiece, best quality, a red apple on a wooden table, still life, soft daylight"
            : "a red apple on a wooden table, still life photo, soft daylight"
        do {
            try await waitForPictureEngine()
            await engine.unload()
            _ = try await images.render(
                spec: spec, folder: folder, prompt: prompt, negative: "lowres, blurry, text, watermark", seed: 42,
                progress: { _ in }, label: "preparing the photo model for this phone"
            )
        } catch {
            SpecializationRecord.notePrepareAttempt(folder: folder)
        }
    }

    /// A picture he is waiting on doesn't start on a hot phone: it waits while iOS reports the
    /// phone as seriously hot or worse, up to `HeatPacing.maxWait`, then starts anyway. Not in the
    /// background (that time is short), and Night mode pauses for heat on its own.
    private func waitForCoolerPhone() async throws {
        guard !Self.inBackground, HeatPacing.shouldWait(ModelStore.currentHeat) else { return }
        notePicture(.cooling)
        let start = Date()
        while HeatPacing.keepWaiting(ModelStore.currentHeat, waited: Date().timeIntervalSince(start)) {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(HeatPacing.checkEvery))
        }
    }

    func notePicture(_ phase: PictureProgress.Phase?) {
        guard !Self.inBackground, phase != picturePhase else { return }
        picturePhase = phase
        pictureChangedAt = Date()
    }

    /// The photo diagnostics entry of the picture drawn last (`PhotoDebugLog`), so the adult check and
    /// the photo test batch can add to it.
    @ObservationIgnored private(set) var lastDebugID: UUID?

    /// The Studio picture running now can be stopped at once (see studioPicture).
    private var studioAbort: (() -> Void)?
    /// Sets the running Studio step aside so she can answer him first (t135u).
    private var studioPreempt: (() -> Void)?
    private(set) var studioTextRunning = false
    private(set) var studioWaitingForChat = false
    /// Set for the whole of a Studio story, including the wait between its parts.
    private(set) var literatureRunning = false
    /// "Writing part 2 of 3", for the story screen. Nil when idle.
    private(set) var literatureNote: String?

    struct PictureStalled: LocalizedError {
        var reason: String
        var errorDescription: String? { "The picture stopped (\(reason)). Tap Try again." }
    }

    struct PictureEngineStuck: LocalizedError {
        var errorDescription: String? {
            "The picture model is still stuck loading a stopped picture. Close Hope (swipe it away) and open it again, then try again."
        }
    }

    /// Waits (visibly) while the image engine finishes some other picture's model load, which can't
    /// be interrupted. Gives up with a clear error after the loading limit.
    /// `me` is the job or photo asking. Its own call is not a wait: a load can't be stopped part-way,
    /// and waiting on it only showed the stuck letting-go notice.
    func waitForPictureEngine(preparing: (() -> String?)? = nil, me: UUID? = nil, attempt: Int? = nil) async throws {
        let started = Date()
        var noted = false
        var lastKind: PictureEngineWait.Kind?
        defer {
            if noted, let phase = picturePhase, case .waiting = phase { picturePhase = nil }
            if noted { setStage(nil) }
        }
        while true {
            try Task.checkCancellation()
            let holder = images.activity.holder
            // This try's own call is not a wait. An earlier try of the same photo that is still in a
            // load is (visibly): slipping past it put the new try in the engine's lock with no label.
            guard let since = holder?.since,
                  PictureEngineWait.waits(PictureEngineWait.kind(holder: holder, me: me, attempt: attempt, live: livePictureOwners))
            else { break }
            if let what = preparing?() {
                // Hope itself is warming a model (build 32): it can't be interrupted, so she says so
                // instead of showing bare dots, and gives it the long first-load limit.
                noted = true
                setStage(.preparing(what))
                if ChatWait.stalled(.preparing(what), elapsed: Date().timeIntervalSince(started)) {
                    throw ChatStalled(message: ChatWait.stalledMessage(.preparing(what)))
                }
            } else {
                let kind = PictureEngineWait.kind(holder: holder, me: me, attempt: attempt, live: livePictureOwners)
                if !PictureEngineWait.waits(kind) { break }
                if kind != lastKind {
                    lastKind = kind
                    EngineLog.add("a picture waits for " + (PictureEngineWait.what(kind) ?? "the engine") + EngineLog.tag(me, attempt))
                }
                let letGo: Bool = switch kind {
                case .lettingGo, .ownEarlierTry: true
                default: images.activity.isLettingGo
                }
                noted = true
                setStage(.waitingForPicture(letGo: letGo))
                notePictureIfWaiting(PictureEngineWait.what(kind) ?? "the picture model to finish an earlier picture")
                if letGo {
                    if Date().timeIntervalSince(max(since, started)) > PictureProgress.limit(.loading, firstLoad: true) {
                        EngineLog.add("gave up waiting: the engine is still inside a call that can't be interrupted")
                        throw PictureEngineStuck()
                    }
                } else if Date().timeIntervalSince(started) > PictureProgress.limit(.waiting(""), firstLoad: false) {
                    EngineLog.add("gave up waiting for the engine")
                    throw PictureEngineStuck()
                }
            }
            try await Task.sleep(for: .seconds(1))
        }
    }

    /// Owners with a live task right now (build 33): the chat photo or GIF holding the slot, and the
    /// Studio job whose picture runs. Anything else holding the engine has been stopped.
    private var livePictureOwners: Set<UUID> {
        var live: Set<UUID> = []
        if let id = renderSlot.holder { live.insert(id) }
        if let id = studioJobID { live.insert(id) }
        if studioToken != nil, let job = JobCenter.shared.running?.id { live.insert(job) }
        return live
    }

    /// The picture he is making right now: the chat photo or GIF in the slot, or the Studio or
    /// comic job that is drawing. Nil when nothing is drawing.
    var currentLivePhoto: UUID? {
        guard isRendering else { return nil }
        if studioToken == nil { return renderSlot.holder }
        return studioJobID ?? images.activity.holder?.owner ?? JobCenter.shared.running?.id
    }

    /// Jobs screen > Release picture model (build 33): stops other pictures and, when nothing he
    /// is making still holds the model, tells the engine to let go and unloads it.
    /// The picture he is making is left running. A Core ML load can't be stopped part-way, and
    /// cancelling that picture is what made the next try wait on it.
    func releasePictureModelNow(modelStore: ModelStore?) async -> String {
        let live = currentLivePhoto
        EngineLog.add("Release picture model tapped" + (live != nil ? "; a picture you asked for is running and is kept" : ""))
        stopOtherPictures(except: live)
        modelStore?.stopModelPrep()
        let holder = images.activity.holder
        if PictureEngineWait.releaseAbandons(holder: holder, livePhoto: live) {
            images.activity.abandon()
        }
        // A stopped picture may have kept its load for a minute. Drop that timer before an unload,
        // so it can't unload the pipeline the picture he is making loads next.
        await images.invalidateKeeps()
        let activity = images.activity
        // His picture holds the model: leave that call, including a load that can't be interrupted.
        let photoHoldsIt = live != nil && activity.holder?.owner == live
        if !photoHoldsIt {
            _ = await TimeLimit.value(limit: 20) { () async -> Bool? in
                while activity.isBusy {
                    if Task.isCancelled { return nil }
                    try? await Task.sleep(for: .milliseconds(250))
                    if live != nil, activity.holder?.owner == live { return nil }
                }
                return true
            }
            // Never unload under a picture he asked for: a retry waiting on its earlier try's load
            // draws with what that load leaves in memory. Unloading it made the retry load again.
            if PictureEngineWait.releaseUnloads(livePhoto: live, engineBusy: activity.isBusy) { await images.unload() }
        }
        return PictureEngineWait.releaseMessage(holder: activity.holder, sparedLivePhoto: live != nil)
    }

    /// Stops pictures other than the one he is making. That one keeps its task and its engine call.
    private func stopOtherPictures(except livePhoto: UUID?) {
        if let studioJob = studioJobID {
            if PictureEngineWait.releaseCancels(job: studioJob, livePhoto: livePhoto) { studioAbort?() }
        } else {
            studioAbort?()
        }
        if let id = renderSlot.holder, PictureEngineWait.releaseCancels(job: id, livePhoto: livePhoto) {
            releaseRender(id: id, note: stoppedNote)
        }
        stopBackgroundWork()
        ComicJobs.shared.stopAll(except: livePhoto)
    }

    /// A call Release or Stop already abandoned is still inside a load, which can't be interrupted.
    /// Wait for it to return before the next picture loads. No job is queued during this wait:
    /// the chat capsule was showing "1 job waiting" for a photo that had not started.
    private func waitUntilPictureEngineFree() async -> Bool {
        let started = Date()
        let limit = PictureProgress.limit(.loading, firstLoad: true)
        while images.activity.isBusy {
            if Task.isCancelled { return false }
            if Date().timeIntervalSince(started) > limit { return false }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return true
    }

    struct ChatStalled: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// A stop (his Stop, a new message, leaving the chat), not a failure. Its system text
    /// ("Swift.CancellationError error 1") is never shown to him.
    nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let url = error as? URLError, url.code == .cancelled { return true }
        return Task.isCancelled
    }

    /// Sets or clears what her reply is waiting on. Unchanged stages keep their start time.
    func setStage(_ next: ChatStage?) {
        guard let next else {
            if stage != nil { stage = nil }
            return
        }
        if stage?.stage != next { stage = (next, Date()) }
    }

    /// Waits (with a limit) for her background writing and memory upkeep to let go before a reply.
    /// Returns the error to show when one of them is still going after the limit.
    private func waitForOtherWork() async -> String? {
        for task in [backgroundTask, upkeepTask].compactMap({ $0 }) {
            setStage(.finishingOtherWork)
            if (try? await BoundedWait.wait(for: task, limit: Self.waitLimit)) == .timedOut {
                return ChatWait.stalledMessage(.finishingOtherWork)
            }
        }
        return nil
    }

    /// Stops a cold read that makes no progress at all for `ChatWait.readStallLimit` (the read stops
    /// between chunks, so it can be cancelled), instead of leaving the dots up for good.
    private func startReadWatchdog() -> Task<Void, Never> {
        readStalled = false
        return Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                guard let current = self.stage, current.stage == .reading else { continue }
                let changed = self.prefill.snapshot()?.changed ?? current.since
                if Date().timeIntervalSince(max(changed, current.since)) > ChatWait.readStallLimit {
                    self.readStalled = true
                    self.generationTask?.cancel()
                    return
                }
            }
        }
    }

    /// She stops what she was preparing on her own and waits for it to let go, but never forever: the
    /// wait ends at the limit, or the moment the picture asking is cancelled (`await task.value` alone
    /// ignores both, which is how a retried picture could sit waiting for work that never ends).
    private func yieldToHimBounded() async throws {
        guard !Self.inBackground, let task = backgroundTask else { return }
        stopBackgroundWork()
        if try await BoundedWait.wait(for: task, limit: Self.waitLimit) == .timedOut {
            throw PictureStalled(reason: "it waited about 3 minutes for her to stop what she was preparing on her own")
        }
    }

    /// Waits for memory upkeep to finish before a picture, with the same limit and cancelling as above.
    private func waitForUpkeepBounded() async throws {
        guard let task = upkeepTask else { return }
        if try await BoundedWait.wait(for: task, limit: Self.waitLimit) == .timedOut {
            throw PictureStalled(reason: "it waited about 3 minutes for her to finish saving what she remembers")
        }
    }

    private func notePictureIfWaiting(_ what: String) {
        if picturePhase == .waiting(what) { return }
        notePicture(.waiting(what))
    }
    /// What she's doing while busy, in words for the Studio screens (nil when free).
    var busyReason: String? {
        if images.activity.isLettingGo { return "letting go of a stopped picture" }
        if isLooking { return "looking at a photo" }
        if isRendering { return "making a photo in the chat" }
        if isGenerating { return literatureRunning ? "writing a story" : "writing in the chat" }
        return nil
    }

    private var generationTask: Task<Void, Never>?
    private var upkeepTask: Task<Void, Never>?
    /// Whether her last chat prompt had the photo rules, so the memory and photo prompts built after
    /// it start with exactly the same text and the engine reuses what it already read.
    private var photosInPrompt = false
    private let engine = LLMEngine.shared
    private let userName = "Graham"

    // MARK: Loading

    func ensureLoaded(modelStore: ModelStore, settings: AppSettings) async -> Int? {
        defer { setStage(nil) }
        // Her own background writing is told to stop and given a limited time to let go (it used to be
        // waited on with no limit, with only the typing dots showing).
        if !Self.inBackground, let task = backgroundTask {
            stopBackgroundWork()
            setStage(.finishingOtherWork)
            if (try? await BoundedWait.wait(for: task, limit: Self.waitLimit)) == .timedOut {
                errorText = ChatWait.stalledMessage(.finishingOtherWork)
                return nil
            }
        }
        guard let url = modelStore.modelURL else {
            errorText = "The model is not installed."
            return nil
        }
        isLoadingModel = true
        defer { isLoadingModel = false }
        // The image model and the chat model are never in memory together. A stopped picture whose
        // model load is still finishing is waited for with a time limit, not forever.
        do { try await waitForPictureEngine(preparing: { [weak modelStore] in modelStore?.warmingNow }) } catch {
            if !Self.isCancellation(error) { errorText = error.localizedDescription }
            return nil
        }
        setStage(.loadingModel)
        await images.unload()
        do {
            let draft = modelStore.hosted.draftURL
            let tokens = try await engine.prepare(modelURL: url, sizeBytes: modelStore.modelBytes, temperature: Float(settings.temperature),
                                                  draftURL: draft, draftBytes: draft == nil ? 0 : HostedCatalog.draft.size)
            UserDefaults.standard.set(tokens, forKey: "loadedContextTokens")
            errorText = nil
            return tokens
        } catch {
            if !Self.isCancellation(error) { errorText = "Could not load the model: \(error.localizedDescription)" }
            return nil
        }
    }

    // MARK: Chat

    func send(_ text: String, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        queueEnv = (context, modelStore, settings)
        stopBackgroundWork()
        // A new message clears the old error line (it used to stay when the reply was queued or
        // was a GIF, until Hope was closed).
        errorText = nil
        let message = ChatMessage(role: .user, text: clean)
        Self.embed(message)
        context.insert(message)
        Self.noteMoodAndDates(clean, at: message.createdAt, context: context)
        // Talk mode: one yes/no vote per message from the embedding just stored (no model loaded).
        TalkModeCenter.shared.observe(clean, vector: message.embeddingData.map(Retrieval.decode))
        try? context.save()
        if photoArmed {
            photoArmed = false
            photoAskIDs = Array((photoAskIDs + [message.id]).suffix(PhotoAsk.kept))
            reservePhotoTime(message.id)
            settlePhotoReservationLater()
            // An armed message is always a photo request, never a GIF ask.
            guard !queueIfBusy(context: context, modelStore: modelStore, settings: settings) else { return }
            reply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: true)
            return
        }
        // "Turn this into a gif": her answer is the GIF of the latest photo in the chat.
        if ChatGIF.isAsk(clean), let source = Self.latestGIFSource(in: context, before: message) {
            // A movement in the ask ("make it move: ...") makes a moving clip in that pose.
            makeGIF(from: source, pose: MotionClip.pose(fromAsk: clean), context: context, modelStore: modelStore, settings: settings)
            return
        }
        guard !queueIfBusy(context: context, modelStore: modelStore, settings: settings) else { return }
        reply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: true)
    }

    /// Never makes him wait to type. While she's writing, his message waits for her to finish and
    /// is answered with any others right after. While a chat photo renders, his message waits for the
    /// photo (N1); `answerNow` stops it on purpose. Returns true when the reply was queued.
    private func queueIfBusy(context: ModelContext, modelStore: ModelStore, settings: AppSettings) -> Bool {
        queueEnv = (context, modelStore, settings)
        // His chat comes first (t135u). A comic or caption writing with her text model stops that
        // step and writes it again after her reply. A Studio picture (cover, panel, caption photo)
        // can't share memory with the text model, so it's set aside and drawn again from the start
        // once she has answered, unless it's nearly done, in which case she answers right after it.
        if isGenerating, studioTextRunning {
            replyQueued = true
            studioPreempt?()
            return true
        }
        if isRendering, studioToken != nil {
            replyQueued = true
            if (studioProgress ?? 0) < 0.7 { studioPreempt?() }
            return true
        }
        if isGenerating {
            replyQueued = true
            return true
        }
        if isRendering {
            // Design review 2, N1 (Graham approved 2026-12-18): his text waits for the photo by default.
            // Stopping a chat photo to answer costs a chat warm-up and a photo reload and redraw, minutes
            // and heat. "Answer now" (long-press Send) still stops it on purpose.
            replyQueued = true
            return true
        }
        return false
    }

    /// His text is waiting for a chat photo to finish (N1): the composer says so.
    var waitingForPhoto: Bool { replyQueued && isRendering && studioToken == nil }

    /// About how long the photo has left, in words ("about 2 min"), when known.
    var photoTimeLeft: String? {
        guard let seconds = renderInfo?.secondsLeft, seconds.isFinite, seconds > 0 else { return nil }
        let minutes = max(1, Int((seconds / 60).rounded()))
        return "about \(minutes) min"
    }

    /// Long-press Send > "Answer now (the photo starts over)" (N1): stops the photo drawing now so she can
    /// answer, then draws it again from the start, same seed. His deliberate choice.
    func answerNow(context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        queueEnv = (context, modelStore, settings)
        guard isRendering, studioToken == nil, let id = renderInfo?.messageID,
              let message = Self.chatMessages(in: context).first(where: { $0.id == id }) else { return }
        pausedRenders.append((id, renderSeed ?? message.imageSeed.map { UInt32(truncatingIfNeeded: $0) }))
        cancelRenderSoon(id: id, note: "Stopped so she could answer you; it starts over right after.",
                         gifNote: "Stopped so she could answer you; the GIF starts over right after.", keepQueued: false)
        // The reply starts once the stopped render has let go of the image model.
        replyQueued = true
    }

    /// When she's free: queued messages first (answered together), then any paused photo.
    private func drainSoon() {
        guard !drainScheduled, replyQueued || !pausedRenders.isEmpty else { return }
        drainScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.drainScheduled = false
            guard !self.isBusy else { return }
            if self.replyQueued {
                guard let env = self.queueEnv else { return }
                self.replyQueued = false
                let history = Self.chatMessages(in: env.context)
                guard history.last?.role == .user else { return self.drainSoon() }
                let unanswered = history.reversed().prefix { $0.role == .user }
                if let photo = unanswered.first(where: { $0.attachmentFileName != nil && $0.attachmentDescription == nil }),
                   let urls = env.modelStore.visionURLs {
                    self.lookThenReply(photo, urls: urls, context: env.context, modelStore: env.modelStore, settings: env.settings)
                } else {
                    self.reply(context: env.context, modelStore: env.modelStore, settings: env.settings, countsAsTurn: true)
                }
                return
            }
            // A picture stopped in the background waits for him to come back.
            guard UIApplication.shared.applicationState != .background else { return }
            guard !self.pausedRenders.isEmpty else { return self.wakeAfterPhotoSoon() }
            let paused = self.pausedRenders.removeFirst()
            let context = self.queueEnv?.context ?? self.pictureQueueEnv?.context
            let modelStore = self.queueEnv?.modelStore ?? self.pictureQueueEnv?.modelStore
            guard let context, let modelStore else {
                self.pausedRenders.insert(paused, at: 0)
                return
            }
            if let message = Self.chatMessages(in: context).first(where: { $0.id == paused.id }), message.imageFileName == nil {
                if message.gifSourceID != nil {
                    self.renderGIF(message, context: context, modelStore: modelStore)
                } else {
                    self.render(message, seed: paused.seed, context: context, modelStore: modelStore)
                }
            } else {
                BackgroundRender.updateQueue { $0.remove(paused.id) }
                self.drainSoon()
            }
        }
    }

    // MARK: Waking her after a photo (design review 2, N2)

    /// A chat photo was just shown and nothing else is waiting.
    private var photoJustRevealed = false

    /// After her photo is shown, she starts waking up while he looks at it, so his reply doesn't pay the
    /// whole 5-7 minute warm-up afterwards. Only while Hope is in front, only on a cool phone, only when
    /// nothing is queued, and never beside another model (the photo model is let go first, as always).
    /// It is the same warm-up his next message would start; nothing extra is loaded.
    private func wakeAfterPhotoSoon() {
        guard photoJustRevealed else { return }
        photoJustRevealed = false
        Task { @MainActor [weak self] in
            // A few seconds for the reveal; if he leaves Hope before the load starts, it doesn't start.
            try? await Task.sleep(for: .seconds(4))
            guard let self, let env = self.queueEnv,
                  UIApplication.shared.applicationState == .active,
                  !self.isBusy, !self.replyQueued, self.pausedRenders.isEmpty,
                  [.nominal, .fair].contains(ProcessInfo.processInfo.thermalState) else { return }
            EngineLog.add("waking her after the photo (cool phone, Hope in front)")
            _ = await self.ensureLoaded(modelStore: env.modelStore, settings: env.settings)
        }
    }

    // MARK: Pictures in the background

    /// Background time asked for when he sent a photo request, before her writing and the photo
    /// model's load (`BackgroundRender.reserve`). Handed to the photo when it starts drawing.
    private var photoReservation: UUID?

    /// He asked for a photo, in front: ask iOS for the time now, so leaving while she writes, picks
    /// the photo or the photo model loads and warms up is covered too.
    private func reservePhotoTime(_ id: UUID) {
        guard UIApplication.shared.applicationState != .background else { return }
        dropPhotoReservation()
        photoReservation = id
        BackgroundRender.shared.reserve(job: id) { [weak self] in
            // The time ran out before a photo started: let it go. Her writing carries on when he's
            // back, and the photo after it.
            self?.dropPhotoReservation()
        }
    }

    private func dropPhotoReservation() {
        guard let id = photoReservation else { return }
        photoReservation = nil
        BackgroundRender.shared.end(job: id, produced: false)
    }

    /// She stopped writing. If no photo started from it (none asked, an error, Stop), the reserved
    /// time is let go.
    private func settlePhotoReservationSoon() {
        guard photoReservation != nil else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !self.isGenerating, !self.isRendering else { return }
            self.dropPhotoReservation()
        }
    }

    /// A request that started nothing (no reply began, nothing queued) must not keep the time.
    private func settlePhotoReservationLater() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, self.photoReservation != nil, !self.isGenerating, !self.isRendering, !self.replyQueued else { return }
            self.dropPhotoReservation()
        }
    }

    private func startBackground(_ id: UUID, isGIF: Bool, seed: UInt32?) {
        let expire: @MainActor () -> Void = { [weak self] in self?.backgroundExpired(id) }
        if let reserved = photoReservation {
            photoReservation = nil
            if BackgroundRender.shared.handOver(from: reserved, to: id, work: isGIF ? .gif : .photo, seed: seed, expire: expire) { return }
            BackgroundRender.shared.end(job: reserved, produced: false)
        }
        BackgroundRender.shared.begin(job: id, isGIF: isGIF, seed: seed, expire: expire)
    }

    /// Background time ran out: stop cleanly, keep it queued, run it again when he's back.
    private func backgroundExpired(_ id: UUID) {
        guard isRendering, renderInfo?.messageID == id else { return }
        backgroundStopped.insert(id)
        if !pausedRenders.contains(where: { $0.id == id }) { pausedRenders.append((id, renderSeed)) }
        cancelRenderSoon(id: id, note: NightMode.leftAppNote,
                         gifNote: NightMode.leftAppGIFNote, keepQueued: true)
    }

    /// The first resume after launch (build 30): chat pictures from before are not restarted.
    private static var firstResume = true

    /// He's back: finish anything left from the background (pictures stopped when the time ran out,
    /// or left over from the app being closed), protect pictures written while locked, and save.
    func resumeAfterBackground(context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        Storage.finishLockedWrites()
        DispatchQueue.global(qos: .utility).async { Storage.relaxPreparedModelCaches() }
        // Background time reserved at a request that never became a photo is let go now.
        if photoReservation != nil, !isGenerating, !isRendering { dropPhotoReservation() }
        BackgroundRender.shared.releaseUnusedReservations(except: Set([photoReservation].compactMap { $0 }))
        try? context.save()
        if queueEnv == nil { queueEnv = (context, modelStore, settings) }
        var saved = BackgroundRender.queue
        // Fresh launch (build 30): chat photos and GIFs left from before Hope closed are not started
        // again on their own, so one that hung can't come back every launch. Each shows Try again,
        // the same way comics left in the queue do (ComicJobs.resumeQueued).
        if Self.firstResume {
            Self.firstResume = false
            let dropped = saved.dropChatPictures()
            if !dropped.isEmpty {
                for message in Self.chatMessages(in: context) where dropped.contains(message.id) && message.imageFileName == nil {
                    message.imageNote = message.gifSourceID != nil
                        ? "The GIF stopped when Hope closed. Ask for it again."
                        : "The photo stopped when Hope closed. Tap Try again."
                }
                try? context.save()
            }
        }
        let jobs = saved.takeResumable()
        for job in jobs where (job.kind == .photo || job.kind == .gif) && renderInfo?.messageID != job.messageID
            && !pausedRenders.contains(where: { $0.id == job.messageID }) {
            pausedRenders.append((job.messageID, job.seed))
        }
        // A captioned photo is made again from its screen (still open); one from a closed app is let go.
        for job in jobs where job.kind == .caption { saved.remove(job.messageID) }
        BackgroundRender.queue = saved
        ComicJobs.shared.resumeQueued(jobs, chat: self, context: context, modelStore: modelStore, settings: settings)
        drainSoon()
    }

    /// Stop everywhere (the Studio and comic screens): her chat work and any Studio picture.
    func stop() {
        studioAbort?()
        stopChat()
    }

    /// Tapping the red line above the composer puts it away.
    func dismissError() {
        errorText = nil
    }

    /// The chat's own Stop: her reply or chat photo only. Studio pictures, comics and captions
    /// running in the background keep going (t135u).
    func stopChat() {
        generationTask?.cancel()
        renderTask?.cancel()
        errorText = nil
        // A chat photo stuck in a model load that can't be interrupted: free the chat now; the engine
        // lets go of the load when it ends (a newer render isn't touched by the old one's cleanup).
        if let id = renderSlot.holder {
            releaseRender(id: id, note: stoppedNote)
        }
        replyQueued = false
        if let env = queueEnv {
            for paused in pausedRenders {
                if let message = Self.chatMessages(in: env.context).first(where: { $0.id == paused.id }), message.imageFileName == nil {
                    message.imageNote = "Photo stopped. Tap Try again."
                }
            }
            try? env.context.save()
        }
        pausedRenders = []
    }

    /// Writes a new version of her last reply.
    func regenerate(context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard !isBusy else { return }
        // Something he shared that she posted is never thrown away by Regenerate.
        while let last = Self.chatMessages(in: context).last, last.role == .assistant, last.foundKindRaw == nil {
            if !last.hearted { Self.recordRejected(last, context: context) }
            removeImageFile(last)
            context.delete(last)
            try? context.save()
        }
        reply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: false)
    }

    func edit(_ message: ChatMessage, to text: String, context: ModelContext) {
        message.text = text
        try? context.save()
    }

    /// A deleted message, held for a few seconds so Undo can put it back exactly where it was.
    struct DeletedMessage {
        let id: UUID
        let roleRaw: String
        let text: String
        let createdAt: Date
        let imageFileName: String?
        let imageSeed: Int?
        let imageScene: String?
        let imageNote: String?
        let imageRequest: String?
        let attachmentFileName: String?
        let attachmentDescription: String?
        let attachmentNote: String?
        /// The picture files' bytes, kept in memory only until the Undo window closes.
        let imageData: Data?
        let attachmentData: Data?
        /// Something he shared that she posted (its kind, file, link and sound). Deleting her post
        /// leaves the file in the Found gallery, so Undo only needs the name.
        var foundKindRaw: String? = nil
        var foundFileName: String? = nil
        var foundSourceURL: String? = nil
        var foundHasAudio = false
    }

    /// The message Undo would restore; cleared after about five seconds.
    private(set) var undoable: DeletedMessage?
    private var undoTask: Task<Void, Never>?

    func delete(_ message: ChatMessage, context: ModelContext) {
        let snapshot = DeletedMessage(
            id: message.id, roleRaw: message.roleRaw, text: message.text, createdAt: message.createdAt,
            imageFileName: message.imageFileName, imageSeed: message.imageSeed, imageScene: message.imageScene,
            imageNote: message.imageNote, imageRequest: message.imageRequest,
            attachmentFileName: message.attachmentFileName, attachmentDescription: message.attachmentDescription,
            attachmentNote: message.attachmentNote,
            imageData: Self.imageURL(message).flatMap { try? Data(contentsOf: $0) },
            attachmentData: Self.attachmentURL(message).flatMap { try? Data(contentsOf: $0) },
            foundKindRaw: message.foundKindRaw,
            foundFileName: message.foundFileName,
            foundSourceURL: message.foundSourceURL,
            foundHasAudio: message.foundHasAudio
        )
        if message.role == .assistant, !message.hearted { Self.recordRejected(message, context: context) }
        removeImageFile(message)
        // Deleting his photo from the chat also removes its copy in the Found gallery.
        if message.role == .user, message.attachmentFileName != nil {
            FoundLibrary.shared.removeCopies(ofMessage: message.id, context: context)
        }
        context.delete(message)
        try? context.save()
        undoable = snapshot
        undoTask?.cancel()
        undoTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.undoable = nil
        }
    }

    /// Deletes several messages at once (Her photos > Select > Delete, after he confirms). Same as
    /// `delete` for each, without an undo: Undo puts back only one message.
    func deleteMany(_ messages: [ChatMessage], context: ModelContext) {
        guard !messages.isEmpty else { return }
        for message in messages {
            if message.role == .assistant, !message.hearted { Self.recordRejected(message, context: context) }
            removeImageFile(message)
            if message.role == .user, message.attachmentFileName != nil {
                FoundLibrary.shared.removeCopies(ofMessage: message.id, context: context)
            }
            context.delete(message)
        }
        try? context.save()
        undoTask?.cancel()
        undoable = nil
    }

    /// Puts the last deleted message back: same id, same time (so the same place), same picture.
    func undoDelete(context: ModelContext) {
        guard let d = undoable else { return }
        undoable = nil
        undoTask?.cancel()
        let message = ChatMessage(role: ChatRole(rawValue: d.roleRaw) ?? .user, text: d.text, createdAt: d.createdAt)
        message.id = d.id
        message.imageSeed = d.imageSeed
        message.imageScene = d.imageScene
        message.imageNote = d.imageNote
        message.imageRequest = d.imageRequest
        message.attachmentDescription = d.attachmentDescription
        message.attachmentNote = d.attachmentNote
        func restore(_ name: String?, _ data: Data?) -> String? {
            guard let name, let data else { return nil }
            let url = Storage.imagesDirectory.appending(path: name)
            guard (try? data.write(to: url, options: [.atomic, .completeFileProtection])) != nil else { return nil }
            Storage.protect(url)
            return name
        }
        message.imageFileName = restore(d.imageFileName, d.imageData)
        message.attachmentFileName = restore(d.attachmentFileName, d.attachmentData)
        message.foundKindRaw = d.foundKindRaw
        // The file stays in the Found gallery when her post is deleted; if it was deleted there
        // meanwhile, the post comes back showing "This is gone."
        message.foundFileName = d.foundFileName.flatMap {
            FileManager.default.fileExists(atPath: Storage.imagesDirectory.appending(path: $0).path) ? $0 : nil
        }
        message.foundSourceURL = d.foundSourceURL
        message.foundHasAudio = d.foundHasAudio
        context.insert(message)
        try? context.save()
        if message.role == .user, message.attachmentFileName != nil, message.attachmentDescription != nil {
            FoundLibrary.shared.addHisPhoto(of: message, context: context)
        }
    }

    /// Regenerate any of her messages: a photo is drawn again with a new look; her latest reply is
    /// written again as before; an earlier reply is rewritten in place from the conversation up to it.
    func regenerate(_ message: ChatMessage, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard !isBusy, message.role == .assistant else { return }
        if message.imageScene != nil {
            newLook(message, context: context, modelStore: modelStore)
            return
        }
        let history = Self.chatMessages(in: context)
        guard let index = history.firstIndex(where: { $0.id == message.id }) else { return }
        if history[index...].allSatisfy({ $0.role == .assistant }) {
            regenerate(context: context, modelStore: modelStore, settings: settings)
            return
        }
        isGenerating = true
        errorText = nil
        generationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.streamingID = nil
                self.isGenerating = false
                self.generationTask = nil
            }
            await self.upkeepTask?.value
            guard let tokens = await self.ensureLoaded(modelStore: modelStore, settings: settings) else { return }
            let relationship = Relationship.current(in: context)
            let turns = self.noted(Self.promptTurns(Array(history[..<index])), history: Array(history[..<index]), context: context)
            let prompt = self.builder(tokens: tokens, photos: false, relationship: relationship)
                .build(profile: relationship.profile, facts: self.memoryLines(context: context), summary: relationship.summary, turns: turns)
            let live = self.live
            live.text = ""
            self.streamingID = message.id
            let batcher = TokenBatcher()
            do {
                try await self.engine.stream(prompt) { token in
                    if let chunk = await batcher.add(token) {
                        await MainActor.run { live.text += chunk }
                    }
                }
                live.text += await batcher.flush()
                let text = ImagePrompt.extractMarker(live.text).text
                if !text.isEmpty, !Task.isCancelled {
                    message.text = text
                    try? context.save()
                }
            } catch let error where !Self.isCancellation(error) {
                self.errorText = "She couldn't answer: \(error.localizedDescription)"
            } catch {}
        }
    }

    /// After a failed reply: sends his last message again as-is (no retyping). A photo she couldn't
    /// look at is looked at again first.
    func retry(context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard !isBusy, let last = Self.chatMessages(in: context).last, last.role == .user else { return }
        canRetry = false
        errorText = nil
        if last.attachmentFileName != nil, last.attachmentDescription == nil, let urls = modelStore.visionURLs {
            lookThenReply(last, urls: urls, context: context, modelStore: modelStore, settings: settings)
        } else {
            reply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: true)
        }
    }

    private func reply(context: ModelContext, modelStore: ModelStore, settings: AppSettings, countsAsTurn: Bool) {
        isGenerating = true
        canRetry = false
        errorText = nil
        generationTask = Task { [weak self] in
            await self?.writeReply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: countsAsTurn)
        }
    }

    /// Her reply to everything so far. Runs inside `generationTask`.
    private func writeReply(context: ModelContext, modelStore: ModelStore, settings: AppSettings, countsAsTurn: Bool) async {
        self.setStage(.starting)
        if let blocked = await self.waitForOtherWork() {
            self.errorText = blocked
            self.canRetry = true
            self.setStage(nil)
            self.isGenerating = false
            self.generationTask = nil
            return
        }
        // Deeper thinking: a thoughtful reply goes to Claude first (his key), so her model isn't even
        // loaded; any problem falls through to Wren on the phone below.
        if await self.thoughtfulCloudReply(context: context, countsAsTurn: countsAsTurn) { return }
        // A critically hot phone: wait a little for it to cool before her model starts (ChatHeat).
        if !Self.inBackground, ChatHeat.plan(ModelStore.currentHeat).waitFirst {
            self.setStage(.coolingDown)
            let start = Date()
            while ChatHeat.keepWaiting(ModelStore.currentHeat, waited: Date().timeIntervalSince(start)) {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .seconds(ChatHeat.checkEvery))
            }
            EngineLog.add("her reply waited \(Int(Date().timeIntervalSince(start)))s for a critically hot phone")
            if Task.isCancelled {
                self.setStage(nil)
                self.isGenerating = false
                self.generationTask = nil
                return
            }
        }
        guard let tokens = await self.ensureLoaded(modelStore: modelStore, settings: settings) else {
            self.canRetry = true
            self.isGenerating = false
            self.generationTask = nil
            return
        }
        let relationship = Relationship.current(in: context)
        let facts = self.memoryLines(context: context)
        let history = Self.chatMessages(in: context)
        let turns = self.noted(Self.promptTurns(history), history: history, context: context)
        let photos = modelStore.imageState == .ready
        // Photos come only from the camera button (his rule), so her chat prompt never carries the photo
        // line and the photo request prompt sits on top of the same text.
        self.photosInPrompt = false
        let lastFromHim = history.last { $0.role == .user }
        // His unanswered messages: the one sent with the camera armed is the photo request.
        let unanswered = history.reversed().prefix { $0.role == .user }
        let armedAsk = history.last?.role == .user
            ? unanswered.first(where: { photoAskIDs.contains($0.id) && $0.attachmentFileName == nil }) : nil
        let wantsPhoto = photos && armedAsk != nil
        let asked = armedAsk.map { PhotoAsk.request($0.text) }
        // Photo continuity: "that photo" means her last one, "same but..." edits it, and by default a new
        // photo follows on from it (same setting, outfit, hair, style, light) unless he asks for something new.
        self.continuation = nil
        if wantsPhoto, let asked, let last = Self.lastPhoto(in: history) {
            let state = last.sceneState ?? Self.fallbackState(last)
            let intent = PhotoContinuity.intent(asked, hasLastPhoto: true)
            let since = history.count - 1 - (history.lastIndex { $0.id == last.id } ?? 0)
            if PhotoContinuity.followsOn(intent: intent, lastAt: last.createdAt, now: Date(), messagesSince: since) {
                self.continuation = (last.id, intent, state)
            }
        }
        // "closer" / "zoom out" right after one of her photos: the same photo again, tighter or wider.
        // Only when her latest message is that photo, so the words in passing later never redraw it.
        let herLatest = history.last { $0.role == .assistant }
        if photos, history.last?.role == .user, lastFromHim?.attachmentFileName == nil,
           let text = lastFromHim?.text, ImagePrompt.isZoomFollowUp(text),
           let lastPhoto = herLatest, let scene = lastPhoto.imageScene {
            if countsAsTurn { relationship.completedTurns += 1 }
            try? context.save()
            self.isGenerating = false
            self.generationTask = nil
            let request = [lastPhoto.imageRequest, text].compactMap { $0 }.joined(separator: ". ")
            let message = ChatMessage(role: .assistant, text: "")
            message.imageScene = scene
            message.imageRequest = request
            message.imageRoomID = lastPhoto.imageRoomID
            context.insert(message)
            try? context.save()
            self.render(message, seed: lastPhoto.imageSeed.map { UInt32(truncatingIfNeeded: $0) }, context: context, modelStore: modelStore)
            return
        }
        if wantsPhoto {
            // Decided in code, not left to the free chat: a constrained prompt writes the hidden image
            // prompt, then a short caption, and the photo is always sent.
            await self.photoReply(request: asked, context: context, modelStore: modelStore,
                                  tokens: tokens, countsAsTurn: countsAsTurn)
            return
        }
        self.promptCompact = false
        let prompt = self.builder(tokens: tokens, photos: false, relationship: relationship)
            .build(profile: relationship.profile, facts: facts, summary: relationship.summary, turns: turns)

        let answer = ChatMessage(role: .assistant, text: "")
        context.insert(answer)
        self.live.text = ""
        self.streamingID = answer.id
        let batcher = TokenBatcher()
        let live = self.live
        var failed = false
        self.setStage(.reading)
        let watchdog = self.startReadWatchdog()
        // Talk mode: a thoughtful reply runs cooler and may run longer; the register's line is in the turn note.
        let talk = TalkModeCenter.shared
        let replyTemperature = Float(talk.temperature(base: settings.temperature))
        let replyTokens = talk.replyTokens
        do {
            try await self.engine.stream(prompt, maxTokens: replyTokens, temperature: replyTemperature) { token in
                if let chunk = await batcher.add(token) {
                    await MainActor.run {
                        live.text += chunk
                        self.setStage(nil)
                    }
                }
            }
        } catch {
            failed = true
            if self.readStalled {
                self.errorText = ChatWait.stalledMessage(.reading)
            } else if !Self.isCancellation(error) {
                self.errorText = "She couldn't answer: \(error.localizedDescription)"
            }
        }
        watchdog.cancel()
        self.setStage(nil)
        live.text += await batcher.flush()
        let (markerless, photo) = ImagePrompt.extractMarker(live.text)
        // A reminder or event she offers: kept as a card he confirms, never saved on its own.
        let (text, action) = PhoneAction.extract(markerless, now: Date())
        answer.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        answer.phoneAction = WorldContextCenter.shared.actionsReady ? action : nil
        // The one text rule (`blocksText`): a reply with a sentence that puts a child or his family next to
        // a sexual word, or a "Never mention" name, is written once more, then replaced by a short line.
        if !failed, !answer.text.isEmpty, !Task.isCancelled, ChildrenGuard.blocksText(answer.text) {
            let again = (try? await self.engine.complete(prompt, maxTokens: 512)).map {
                ImagePrompt.extractMarker($0).text.trimmingCharacters(in: .whitespacesAndNewlines)
            } ?? ""
            answer.text = (!again.isEmpty && !ChildrenGuard.blocksText(again)) ? again : ChildrenGuard.intimateFallback
            live.text = answer.text
        }
        // She answered with only a photo line, and he didn't ask for a photo: she answers in words instead.
        if !failed, answer.text.isEmpty, photo != nil, !Task.isCancelled, let again = await self.wordsOnlyAgain(context: context, tokens: tokens) {
            answer.text = again
            live.text = again
        }
        if failed || answer.text.isEmpty { context.delete(answer) }
        if failed {
            // His message stays where it is; Retry sends it again as-is.
            self.canRetry = true
            try? context.save()
            self.streamingID = nil
            self.isGenerating = false
            self.generationTask = nil
            return
        }
        if countsAsTurn { relationship.completedTurns += 1 }
        TalkModeCenter.shared.replied()
        try? context.save()
        // The typing dots stay up through the check below, so the reply he sees is the final one,
        // shown whole (his request: no word-by-word, no visible rewrite).
        Self.embed(answer)
        try? context.save()
        // No photo without the camera button: a photo line she writes anyway was already dropped above.
        // A reply that describes a photo in words (as if sending one) is written once more in words only.
        if !answer.text.isEmpty, PhotoIntent.describesPhoto(answer.text), !Task.isCancelled,
           let again = await self.wordsOnlyAgain(context: context, tokens: tokens) {
            answer.text = again
            live.text = again
            Self.embed(answer)
            try? context.save()
        }
        self.streamingID = nil
        self.isGenerating = false
        self.generationTask = nil
        // Read aloud when he turned that on (Settings > Her voice). Speech and the upkeep or photo
        // below never run together: whichever starts first, the other waits (VoiceGate).
        if !Task.isCancelled {
            VoiceCenter.shared.replyFinished(answer, inBackground: Self.inBackground)
        }
        // Memory upkeep is queued first; the render waits for it, so the chat model is never unloaded
        // in the middle of it and two models are never in memory together.
        self.scheduleUpkeep(context: context, tokens: tokens, deferred: false)
        self.continuation = nil
    }

    /// Talk mode's deeper thinking: while she's thoughtful and his Anthropic key is saved, Claude writes
    /// her reply (`ThinkingCloudCenter`; what goes out is decided only by HopeCore `ThinkingCloud`). Not for
    /// a photo request or a photo he sent. Returns false, with nothing changed, whenever Wren should answer.
    private func thoughtfulCloudReply(context: ModelContext, countsAsTurn: Bool) async -> Bool {
        let talk = TalkModeCenter.shared
        let cloud = ThinkingCloudCenter.shared
        guard talk.mode == .thoughtful, cloud.ready else { return false }
        let history = Self.chatMessages(in: context)
        guard let last = history.last, last.role == .user, last.attachmentFileName == nil else { return false }
        let unanswered = history.reversed().prefix { $0.role == .user }
        guard !unanswered.contains(where: { photoAskIDs.contains($0.id) }) else { return false }
        let relationship = Relationship.current(in: context)
        // His hard switch: only what was said since he turned it on goes, unscreened (`sessionTurns`).
        let since = talk.hardThoughtful ? talk.thoughtfulSince : nil
        let sent = since.map { start in history.filter { $0.createdAt >= start } } ?? history
        setStage(.thinkingDeeper)
        let written = await cloud.reply(profile: relationship.profile, coreSheet: relationship.coreSheet,
                                        voiceExamples: relationship.voiceExamples, userName: userName,
                                        history: Self.promptTurns(sent), held: since != nil)
        // The one text rule applies to what comes back too.
        let text = written.map { ImagePrompt.extractMarker($0).text.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard !Task.isCancelled, !text.isEmpty, !ChildrenGuard.blocksText(text) else {
            setStage(.starting)
            return false
        }
        setStage(nil)
        let answer = ChatMessage(role: .assistant, text: text)
        context.insert(answer)
        if countsAsTurn { relationship.completedTurns += 1 }
        talk.replied()
        Self.embed(answer)
        try? context.save()
        isGenerating = false
        generationTask = nil
        VoiceCenter.shared.replyFinished(answer, inBackground: Self.inBackground)
        // She keeps learning from these turns like any others: they're in the chat (recall, hearts, her
        // day notes), and the memory upkeep they're due is owed to her next reply on the phone, since her
        // model isn't loaded now.
        scheduleUpkeep(context: context, tokens: 0, deferred: true)
        return true
    }

    /// Her reply written again in words only, when she offered or described a photo he didn't ask for
    /// (photos come only from the camera button). Nil when the new one still describes a photo.
    private func wordsOnlyAgain(context: ModelContext, tokens: Int) async -> String? {
        let request = basePrompt(context: context, tokens: tokens, instruction: PhotoAsk.wordsOnlyInstruction)
        guard let again = try? await engine.complete(request, maxTokens: 512) else { return nil }
        let clean = ImagePrompt.extractMarker(again).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !PhotoIntent.describesPhoto(clean), !ChildrenGuard.blocksText(clean) else { return nil }
        return clean
    }

    /// He asked for a photo: the hidden image prompt from a dedicated prompt (not the free chat),
    /// then her caption, then the photo. Nothing but the photo and caption is shown.
    private func photoReply(request: String?, context: ModelContext, modelStore: ModelStore, tokens: Int, countsAsTurn: Bool) async {
        isPickingPhoto = true
        let watchdog = startPickWatchdog()
        defer {
            watchdog.cancel()
            isPickingPhoto = false
            isGenerating = false
            generationTask = nil
        }
        // One call writes both the hidden description and her caption. When the chat model is warm it
        // sits on top of the same prompt as the chat, so only the new instruction is read; right after
        // a load it uses a short form of the chat instead of reading all of it from scratch.
        promptCompact = !(await engine.isWarm)
        let instruction = continuation.map { ImagePrompt.requestInstruction + "\n" + PhotoContinuity.instruction(previous: $0.state, intent: $0.intent) }
            ?? ImagePrompt.requestInstruction
        let prompt = basePrompt(context: context, tokens: tokens, instruction: instruction)
        let written: String
        do {
            written = try await engine.complete(prompt, maxTokens: 160)
        } catch {
            if pickTimedOut {
                errorText = "She took too long to pick a photo. Tap Retry."
            } else if Self.isCancellation(error) {
                return
            } else {
                errorText = "She couldn't pick a photo: \(error.localizedDescription)"
            }
            canRetry = true
            return
        }
        let parsed = ImagePrompt.parsePhotoReply(written)
        let scene = parsed.scene
        guard !scene.isEmpty, !Task.isCancelled else {
            if pickTimedOut {
                errorText = "She took too long to pick a photo. Tap Retry."
                canRetry = true
            } else if !Task.isCancelled {
                errorText = "She couldn't pick a photo. Tap Retry."
                canRetry = true
            }
            return
        }
        var caption = parsed.caption
        if caption == nil { caption = await writeCaption(scene: scene, context: context, tokens: tokens) }
        if pickTimedOut { caption = nil }
        guard !Task.isCancelled || pickTimedOut else { return }
        let relationship = Relationship.current(in: context)
        if countsAsTurn { relationship.completedTurns += 1 }
        try? context.save()
        // Free the generation flags before rendering starts.
        isGenerating = false
        generationTask = nil
        // Memory upkeep waits for the next reply, so the photo isn't held up by it.
        scheduleUpkeep(context: context, tokens: tokens, deferred: true)
        sendPhoto(scene: scene, caption: caption, request: request, context: context, modelStore: modelStore)
    }

    /// The prompt turns for the chat model. His photos come in as hidden context with his message.
    static func promptTurns(_ messages: [ChatMessage]) -> [PromptMessage] {
        messages.compactMap { message in
            let content: String
            if message.role == .user {
                content = VisionPrompt.turnText(message: message.text, photoDescription: message.attachmentDescription)
            } else if let scene = message.imageScene {
                // Her photo, remembered in the same hidden form she uses to send one.
                content = [message.text, "[photo: \(scene)]"].filter { !$0.isEmpty }.joined(separator: "\n")
            } else {
                content = message.text
            }
            return content.isEmpty ? nil : PromptMessage(role: message.role, content: content)
        }
    }

    // MARK: His photos

    /// Graham sends a photo (with or without text). The chat model leaves memory, the vision model
    /// describes the photo and leaves memory, then the chat model replies with the description as
    /// hidden context. Only a minor in a sexual or intimate setting is refused (`VisionPrompt.checkSent`).
    func send(_ text: String, photo: Data, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let urls = modelStore.visionURLs else { return }
        stopBackgroundWork()
        let fileName: String
        do {
            fileName = try Self.saveAttachment(photo)
        } catch {
            errorText = "Could not keep that photo: \(error.localizedDescription)"
            return
        }
        photoArmed = false
        let message = ChatMessage(role: .user, text: clean)
        message.attachmentFileName = fileName
        context.insert(message)
        try? context.save()
        guard !queueIfBusy(context: context, modelStore: modelStore, settings: settings) else { return }
        lookThenReply(message, urls: urls, context: context, modelStore: modelStore, settings: settings)
    }

    /// The vision model looks at his photo, then she replies. Used for a new photo and for Retry.
    private func lookThenReply(_ message: ChatMessage, urls: (model: URL, projector: URL), context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard let fileName = message.attachmentFileName else { return }
        let clean = message.text
        isGenerating = true
        canRetry = false
        isLooking = true
        errorText = nil
        generationTask = Task { [weak self] in
            guard let self else { return }
            await self.upkeepTask?.value
            // Never more than one model in memory.
            await self.engine.unload()
            await self.images.unload()
            let description: String?
            do {
                description = try await self.vision.describe(
                    photo: Storage.imagesDirectory.appending(path: fileName),
                    model: urls.model,
                    projector: urls.projector
                )
            } catch {
                description = nil
                if !Self.isCancellation(error) {
                    self.errorText = "She couldn't look at the photo: \(error.localizedDescription)"
                }
                self.canRetry = true
            }
            self.isLooking = false
            // She couldn't look: stop here, so Retry looks again instead of replying without it.
            if Task.isCancelled || description == nil {
                self.isGenerating = false
                self.generationTask = nil
                return
            }
            if let description {
                let intimate = ChildrenGuard.intimateContext(recentTurns: Self.chatMessages(in: context).filter { !$0.isSetup }.map(\.text))
                switch VisionPrompt.checkSent(description, intimate: intimate) {
                case .ok(let seen):
                    message.attachmentDescription = seen
                    // Passed: a private copy goes to the Found gallery too.
                    FoundLibrary.shared.addHisPhoto(of: message, context: context)
                case .refused:
                    // Only a minor in a sexual or intimate setting: not passed on, and the photo is not kept.
                    self.removeImageFile(message)
                    message.attachmentFileName = nil
                    message.attachmentNote = "She can't look at that photo."
                }
                try? context.save()
            }
            guard message.attachmentDescription != nil || !clean.isEmpty else {
                self.isGenerating = false
                self.generationTask = nil
                return
            }
            await self.writeReply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: true)
        }
    }

    /// Stores his photo inside the app only: scaled down, re-encoded (which drops location and
    /// other metadata) and written with complete file protection. Never saved to Photos.
    nonisolated static func saveAttachment(_ data: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: VisionCatalog.maxPixelSide,
              ] as CFDictionary),
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.85)
        else { throw VisionEngine.VisionError.unreadablePhoto }
        let name = "his-\(UUID().uuidString).jpg"
        try jpeg.write(to: Storage.imagesDirectory.appending(path: name), options: [.atomic, .completeFileProtection])
        return name
    }

    static func attachmentURL(_ message: ChatMessage) -> URL? {
        message.attachmentFileName.map { Storage.imagesDirectory.appending(path: $0) }
    }

    // MARK: Photos

    /// A short in-character line to go with a photo, written by the chat model separately from the
    /// hidden image prompt. Nil if it doesn't come out clean (the photo is then shown on its own).
    private func writeCaption(scene: String, context: ModelContext, tokens: Int) async -> String? {
        let prompt = basePrompt(context: context, tokens: tokens, instruction: ImagePrompt.captionInstruction(scene: scene))
        guard let written = try? await engine.complete(prompt, maxTokens: 60) else { return nil }
        return ImagePrompt.cleanCaption(written)
    }

    private func sendPhoto(scene: String, caption: String? = nil, request: String? = nil, context: ModelContext, modelStore: ModelStore) {
        let message = ChatMessage(role: .assistant, text: caption ?? "")
        var scene = scene
        if let continuation {
            // Follows on from her last photo: what it had and he didn't change carries over.
            scene = PhotoContinuity.merge(previous: continuation.state, scene: scene, request: request ?? "")
            message.imageContinuesFrom = continuation.from
            let last = Self.message(id: continuation.from, context: context)
            message.imageChainRoot = PhotoContinuity.startImage(intent: continuation.intent, lastID: continuation.from,
                                                                lastRoot: last?.imageChainRoot)
            message.imageContinuityRaw = message.imageChainRoot != nil ? "edit" : "follow"
            self.continuation = nil
        }
        message.imageScene = scene
        message.imageRequest = request
        // The room he picked, or the one his request names; kept so a re-render uses the same room.
        message.imageRoomID = Self.room(for: request, scene: scene, picked: selectedRoomID, context: context)?.id
        if message.imageRoomID == nil, message.imageContinuesFrom != nil, selectedRoomID == nil {
            message.imageRoomID = Self.message(id: message.imageContinuesFrom, context: context)?.imageRoomID
        }
        context.insert(message)
        try? context.save()
        render(message, seed: nil, context: context, modelStore: modelStore)
    }

    /// Renders (or re-renders) a photo message. `seed` nil means her saved look. Never silent: if it
    /// can't start, fails, or stalls (watchdog), the photo shows why, with Try again; a model that
    /// fails after a background switch hands over to the one that worked before.
    func render(_ message: ChatMessage, seed: UInt32?, context: ModelContext, modelStore: ModelStore, isFallbackRetry: Bool = false) {
        guard let scene = message.imageScene else { return }
        guard takePictureTurn(message, seed: seed, context: context, modelStore: modelStore) else { return }
        guard modelStore.imageState == .ready else {
            if message.imageFileName == nil { message.imageNote = Self.photoModelNotReadyNote }
            try? context.save()
            return
        }
        isRendering = true
        let id = message.id
        let generation = acquireRender(message, context: context, isGIF: false)
        let kind = modelStore.imageKind
        let firstLoad = isFirstLoad(kind, modelStore: modelStore)
        renderProgress[id] = 0
        renderInfo = RenderInfo(messageID: id, firstLoad: firstLoad)
        renderSeed = seed
        message.imageNote = nil
        renderTask = Task { [weak self] in
            guard let self else { return }
            // Some other stopped picture may still be inside a load. This photo's own call is not
            // that wait, and it does not show the stuck letting-go notice.
            if let notice = PictureEngineWait.retryLettingGoNotice(holder: self.images.activity.holder, photo: id) {
                self.notePicture(.waiting(notice))
                let free = await self.waitUntilPictureEngineFree()
                guard self.renderSlot.isCurrent(generation) else { return }
                if !free || Task.isCancelled {
                    self.releaseRender(id: id,
                                       note: Task.isCancelled ? self.stoppedNote : PictureEngineStuck().localizedDescription,
                                       failure: Task.isCancelled ? nil : "The picture model didn't let go.")
                    return
                }
                self.picturePhase = nil
            }
            guard self.renderSlot.isCurrent(generation) else { return }
            self.startBackground(id, isGIF: false, seed: seed)
            JobCenter.shared.track(id, kind: .chatPhoto, title: "Her photo in the chat", cancel: { [weak self] in self?.cancelRender(id: id) },
                                   outcome: { [weak self, weak message] in
                                       guard let message else { return (.cancelled, nil) }
                                       if self?.pausedRenders.contains(where: { $0.id == id }) == true { return (.queued, "Paused while she answered you") }
                                       return message.imageFileName != nil ? (.done, nil) : (.failed, message.imageNote ?? "It didn't finish.")
                                   })
            // It has the turn now. The capsule was calling this "waiting" while the model was held.
            JobCenter.shared.began(id)
            // The watchdog: gives up on a wait, a model that never starts or a step that never ends.
            let watchdog = self.startRenderWatchdog(id: id, generation: generation, modelStore: modelStore, isGIF: false)
            var produced = false
            defer {
                watchdog.cancel()
                self.endRender(id: id, generation: generation, produced: produced)
            }
            var retryWithFallback = false
            do {
                let continues = Self.message(id: message.imageContinuesFrom, context: context)
                let edit = message.imageContinuityRaw == "edit"
                let chainStart = edit ? Self.message(id: message.imageChainRoot, context: context) : nil
                // A recent photo read too young: this one leads with the older words from its first draw,
                // so he isn't left waiting through a rejected draw, a check and a redraw again.
                var (image, useSeed) = try await self.makePicture(
                    scene: self.leadingOlder(scene, modelStore: modelStore), request: message.imageRequest, seed: seed, roomID: message.imageRoomID,
                    continueFrom: continues, edit: edit, startFrom: chainStart,
                    fixedChatPhoto: FeatureFlags.chatPhotoFixOn,
                    context: context, modelStore: modelStore
                ) { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.renderSlot.isCurrent(generation) else { return }
                        self.renderProgress[id] = fraction
                        JobCenter.shared.progress(id, fraction, detail: self.pictureStatus)
                        BackgroundRender.shared.progress(job: id, fraction: fraction)
                        guard var info = self.renderInfo else { return }
                        if info.stepsStartedAt == nil {
                            info.stepsStartedAt = Date()
                            info.firstFraction = fraction
                        }
                        info.fraction = fraction
                        info.lastChange = Date()
                        self.renderInfo = info
                    }
                }
                if FeatureFlags.chatPhotoFixOn, Self.photoCheckOn {
                    // The check uses the vision model on the GPU, which iOS doesn't allow an iPhone
                    // app in the background. The drawing is done, so the system progress closes and
                    // the check (never skipped: it is also the under-18 check) runs when he's back.
                    try await self.waitInFrontForCheck(id: id, generation: generation)
                    guard let kept = try await self.reviewedChatPhoto(
                        image: image, seed: useSeed, scene: scene, request: message.imageRequest,
                        roomID: message.imageRoomID, continueFrom: continues, edit: edit, startFrom: chainStart,
                        context: context, modelStore: modelStore,
                        progress: { fraction in
                            Task { @MainActor [weak self] in
                                guard let self, self.renderSlot.isCurrent(generation) else { return }
                                self.renderProgress[id] = fraction
                                JobCenter.shared.progress(id, fraction, detail: self.pictureStatus)
                            }
                        },
                        reviewMessage: id,
                        generation: generation
                    ) else {
                        guard self.renderSlot.isCurrent(generation) else { return }
                        message.imageNote = "She can't send that photo."
                        try? context.save()
                        return
                    }
                    image = kept.0
                    useSeed = kept.1
                } else {
                    // Hard rule: every chat photo is checked as an adult even with "Check each photo" off. Not only
                    // the ones his words make intimate: her photo-real model can undress her when he asked for clothes.
                    try await self.waitInFrontForCheck(id: id, generation: generation)
                    // His call (2026-12-08): the status bubble says "Checking the photo…" and the picture shows
                    // once, clear and full size, only after the check passes. A failed one is never shown.
                    self.notePicture(.checking)
                    var verdict = await self.adultGate(image, scene: scene, request: message.imageRequest, modelStore: modelStore)
                    // One redraw (new seed) when the picture read too young; never more, never a loop.
                    if case .readYoung = verdict, self.renderSlot.isCurrent(generation) {
                        EngineLog.add("adult check: redrawing once with a new seed and older age words")
                        self.startRedrawStatus(id: id, note: "Didn't pass the check. Drawing a new one…")
                        // The one redraw leads with older age words, so the new picture reads as the adult she is.
                        let again = try await self.makePicture(
                            scene: AdultGate.olderLook(illustrated: modelStore.imageSpec.illustrated) + ", " + scene, request: message.imageRequest, seed: UInt32.random(in: 1...UInt32.max), roomID: message.imageRoomID,
                            continueFrom: continues, edit: edit, startFrom: chainStart,
                            fixedChatPhoto: FeatureFlags.chatPhotoFixOn, context: context, modelStore: modelStore
                        ) { fraction in
                            Task { @MainActor [weak self] in
                                guard let self, self.renderSlot.isCurrent(generation) else { return }
                                self.noteRenderStep(id: id, fraction: fraction)
                            }
                        }
                        try await self.waitInFrontForCheck(id: id, generation: generation)
                        self.notePicture(.checking)
                        verdict = await self.adultGate(again.0, scene: scene, request: message.imageRequest, modelStore: modelStore)
                        if case .pass = verdict { (image, useSeed) = again }
                    }
                    if case .pass = verdict {} else {
                        guard self.renderSlot.isCurrent(generation) else { return }
                        message.imageNote = verdict.note
                        EngineLog.add("adult check: photo not kept: \(verdict.note)")
                        try? context.save()
                        return
                    }
                }
                // Replaced or released while it drew (a retry, Stop, the watchdog): its picture is dropped.
                guard self.renderSlot.isCurrent(generation) else { return }
                guard let data = UIImage(cgImage: image).pngData() else { throw ImageEngine.ImageError.noImage }
                let name = "\(UUID().uuidString).png"
                let url = Storage.imagesDirectory.appending(path: name)
                try Storage.writePicture(data, to: url)
                self.removeImageFile(message)
                message.imageFileName = name
                self.photoJustRevealed = true
                message.imageSeed = Int(useSeed)
                message.imageNote = nil
                message.recipeData = self.lastRecipe.flatMap { try? JSONEncoder().encode($0) }
                message.sceneState = self.lastSceneState
                UserDefaults.standard.set(true, forKey: "imageLoaded.\(kind.rawValue)")
                modelStore.imageRenderSucceeded()
                produced = true
            } catch PictureError.refused {
                guard self.renderSlot.isCurrent(generation) else { return }
                message.imageNote = "She can't send that photo."
            } catch PictureError.modelUpdating {
                guard self.renderSlot.isCurrent(generation) else { return }
                message.imageNote = PictureError.modelUpdating.localizedDescription
            } catch {
                // A replaced or released attempt (its slot was freed with the reason already shown) says nothing.
                guard self.renderSlot.isCurrent(generation) else { return }
                if Task.isCancelled, self.backgroundStopped.contains(id) {
                    message.imageNote = NightMode.leftAppNote
                } else if Task.isCancelled, self.pausedRenders.contains(where: { $0.id == id }) {
                    message.imageNote = "Paused while she answers you; it picks up right after."
                } else if Task.isCancelled {
                    message.imageNote = message.imageFileName == nil ? "Photo stopped. Tap Try again." : nil
                } else if error is PictureStalled || error is PictureEngineStuck {
                    // It waited on something else (not the photo model's doing); the error already says what to do.
                    message.imageNote = error.localizedDescription
                } else if CIRender.inBackground || UIApplication.shared.applicationState == .background {
                    // Failed while Hope was in the background (iOS refused the work there): never a
                    // reason to switch his photo model. Drawn again, same seed, when he's back.
                    EngineLog.add("photo stopped in the background: \(error.localizedDescription)")
                    self.backgroundStopped.insert(id)
                    if !self.pausedRenders.contains(where: { $0.id == id }) { self.pausedRenders.append((id, seed)) }
                    message.imageNote = NightMode.leftAppNote
                } else if PictureProgress.isAfterLastStep(self.picturePhase) {
                    // Failed while finishing (the decoder): never a reason to switch the photo model (build 30).
                    self.noteFinishingStall(modelStore: modelStore)
                    message.imageNote = "The photo didn't finish: \(error.localizedDescription) Tap Try again."
                } else if !isFallbackRetry, modelStore.imageRenderFailed(error.localizedDescription) {
                    message.imageNote = "Trying the photo model that worked before…"
                    retryWithFallback = true
                } else {
                    message.imageNote = "The photo didn't come out: \(error.localizedDescription) Tap Try again."
                }
            }
            try? context.save()
            if retryWithFallback {
                // Runs after this render has cleared its busy state.
                Task { @MainActor [weak self] in
                    self?.render(message, seed: seed, context: context, modelStore: modelStore, isFallbackRetry: true)
                }
            }
        }
    }

    /// Try again on a photo that didn't come out, with the same look.
    /// A photo asked for while her photo model is still downloading. The chat sends the newest one
    /// of these again once the model is ready (ChatView); nothing loads the model early.
    static let photoModelNotReadyNote = "Her photos are still downloading. This one comes once they're ready."

    func retryPhoto(_ message: ChatMessage, context: ModelContext, modelStore: ModelStore) {
        if message.gifSourceID != nil { return renderGIF(message, context: context, modelStore: modelStore) }
        render(message, seed: message.imageSeed.map { UInt32(truncatingIfNeeded: $0) }, context: context, modelStore: modelStore)
    }

    /// Jobs screen: cancel one chat photo (her chat replies keep going).
    func cancelRender(id: UUID) {
        pausedRenders.removeAll { $0.id == id }
        // Cancelled is cancelled: never picked up again after a relaunch, running or only waiting (build 30).
        BackgroundRender.updateQueue { $0.remove(id) }
        guard renderSlot.holder == id else { return }
        releaseRender(id: id, note: stoppedNote)
    }

    /// What a photo or GIF that was stopped says (Try again for a photo).
    private var stoppedNote: String { renderRef?.isGIF == true ? "GIF stopped." : "Photo stopped. Tap Try again." }

    /// True when this call should start a picture now.
    /// The picture already in the slot is left running, so Retry does not cancel it and then wait
    /// on the load that cancel cannot interrupt. A different picture asked for while one is running
    /// is queued behind it; the running one is not cancelled and does not refuse the new one.
    private func takePictureTurn(_ message: ChatMessage, seed: UInt32?, context: ModelContext, modelStore: ModelStore) -> Bool {
        pictureQueueEnv = (context, modelStore)
        if case .leaveRunning = PictureEngineWait.next(holder: images.activity.holder, retrying: message.id, slotHolder: renderSlot.holder) {
            EngineLog.add("Try again: this photo is already being made, so it is left running" + EngineLog.tag(message.id, renderSlot.generation))
            return false
        }
        supersedeRender(of: message.id)
        guard !isBusy else {
            EngineLog.add("a picture asked while busy (" + (isGenerating ? "she is replying" : "a picture is running") + ")" + EngineLog.tag(message.id, nil))
            if PictureEngineWait.queuesBehind(livePhoto: currentLivePhoto, asking: message.id) {
                if !pausedRenders.contains(where: { $0.id == message.id }) {
                    pausedRenders.append((message.id, seed))
                }
                if message.imageFileName == nil {
                    message.imageNote = "This picture starts when the one already running finishes."
                }
            } else if message.imageFileName == nil {
                message.imageNote = "She's busy right now. Tap Try again in a moment."
            }
            try? context.save()
            return false
        }
        return true
    }

    /// The photo or GIF named is already being made and is made again (a retry): the old attempt is
    /// stopped and replaced at once. The new attempt never waits for the old one's slot.
    /// Not used for the attempt that still holds the slot; that one is left running.
    private func supersedeRender(of id: UUID) {
        guard isRendering, studioToken == nil, renderSlot.holder == id else { return }
        releaseRender(id: id)
    }

    /// A new chat photo or GIF attempt takes the slot (replacing any older one).
    private func acquireRender(_ message: ChatMessage, context: ModelContext, isGIF: Bool) -> Int {
        pausedRenders.removeAll { $0.id == message.id }
        picturePhase = nil
        renderRef = RenderRef(id: message.id, message: message, context: context, isGIF: isGIF)
        return renderSlot.acquire(message.id)
    }

    /// An attempt ends the normal way (finished, failed, stopped or cancelled, and returned). Only the
    /// current attempt clears the shared state; one that was replaced or released has nothing left to clear.
    private func endRender(id: UUID, generation: Int, produced: Bool) {
        guard renderSlot.release(generation) else { return }
        let stopped = backgroundStopped.remove(id) != nil
        dropPhotoReservation()
        finishRender(id: id)
        BackgroundRender.shared.end(job: id, produced: produced, keepQueued: stopped)
    }

    /// Frees the picture slot now, whatever the attempt holding it is still doing (stuck in a model
    /// load, waiting on something that never ends). That attempt is stale from now on: when it does
    /// return it changes nothing. Used by Stop, Cancel on the Jobs screen, the watchdog, a retry of
    /// the same photo, the app being left, and a reply being written first.
    private func releaseRender(id: UUID, note: String? = nil, keepQueued: Bool = false, failure: String? = nil) {
        guard renderSlot.holder == id else { return }
        EngineLog.add("chat picture released" + EngineLog.tag(id, renderSlot.generation) + (failure.map { ": " + $0 } ?? ""))
        renderSlot.forceRelease()
        renderTask?.cancel()
        // A model load can't be interrupted: the engine lets go of it as soon as it ends.
        images.activity.abandon()
        backgroundStopped.remove(id)
        if let note, let ref = renderRef, ref.id == id, let message = ref.message, message.imageFileName == nil {
            message.imageNote = note
            try? ref.context.save()
        }
        BackgroundRender.shared.end(job: id, produced: false, keepQueued: keepQueued)
        dropPhotoReservation()
        finishRender(id: id, failure: failure)
    }

    /// Tells the running photo to stop (it does at its next step) and, if it is stuck in something
    /// that ignores that, frees its slot anyway after a short grace.
    private func cancelRenderSoon(id: UUID, note: String, gifNote: String, keepQueued: Bool) {
        renderTask?.cancel()
        let generation = renderSlot.generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.cancelGrace))
            guard let self, self.renderSlot.isCurrent(generation), self.renderSlot.holder == id else { return }
            self.releaseRender(id: id, note: self.renderRef?.isGIF == true ? gifNote : note, keepQueued: keepQueued)
        }
    }

    private func finishRender(id: UUID, failure: String? = nil) {
        if let failure {
            JobCenter.shared.finish(id, .failed, reason: failure)
        } else {
            JobCenter.shared.finishSoon(id)
        }
        picturePhase = nil
        renderProgress[id] = nil
        renderInfo = nil
        renderRef = nil
        isRendering = false
        renderTask = nil
        if photoCheck?.messageID == id { dropPhotoReview() }
    }

    /// Why a running chat picture counts as stuck, if it does: no change for longer than its phase's
    /// limit (about 3 minutes waiting or drawing; longer for a model load, which can't report progress).
    private func renderStall(info: RenderInfo, now: Date) -> (reason: String, blamesModel: Bool)? {
        if let phase = picturePhase {
            let since = max(pictureChangedAt, info.lastChange)
            guard let reason = PictureProgress.stalled(phase, since: since, firstLoad: info.firstLoad, now: now) else { return nil }
            return (reason, PictureStall.blamesModel(phase))
        }
        let limit = info.loading ? (info.firstLoad ? Self.firstLoadTimeout : Self.loadTimeout) : Self.stepTimeout
        guard now.timeIntervalSince(info.lastChange) > limit else { return nil }
        return (info.loading ? "the photo model didn't start in \(Int(limit / 60)) minutes" : "a step took over \(Int(limit / 60)) minutes", true)
    }

    /// Gives up on a picture that stopped making progress: frees its slot, shows why on the photo
    /// with Try again and marks its job failed on the Jobs screen.
    private func failRender(id: UUID, reason: String, blamesModel: Bool, modelStore: ModelStore, isGIF: Bool) {
        // After the last step (finishing or decoding) the photo model is never blamed or switched and
        // nothing is deleted; a portrait or landscape pack is set aside for square instead (build 30).
        noteFinishingStall(modelStore: modelStore)
        let switched = blamesModel && !isGIF && !PictureProgress.isAfterLastStep(picturePhase) && modelStore.imageRenderFailed(reason)
        releaseRender(id: id, note: PictureStall.note(reason: reason, switchedModel: switched, isGIF: isGIF),
                      failure: "It stopped: \(reason).")
    }

    /// Watches one chat picture (photo or drawn GIF). Ends with it. Time the app was suspended doesn't count.
    private func startRenderWatchdog(id: UUID, generation: Int, modelStore: ModelStore, isGIF: Bool) -> Task<Void, Never> {
        Task { [weak self] in
            var lastTick = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                let now = Date()
                let slept = now.timeIntervalSince(lastTick)
                lastTick = now
                guard !Task.isCancelled, let self, self.renderSlot.isCurrent(generation), var info = self.renderInfo else { return }
                if slept > 30 || CIRender.inBackground {
                    // The app was suspended (he left and the time ran out), or is in the background,
                    // where iOS may hold the work back: not a stall, and never a reason to switch
                    // his photo model. Background expiry stops it cleanly if it really can't go on.
                    info.lastChange = now
                    self.renderInfo = info
                    self.pictureChangedAt = now
                    continue
                }
                // The Jobs screen shows what it is doing right now.
                JobCenter.shared.progress(id, nil, detail: self.pictureStatus)
                guard let stall = self.renderStall(info: info, now: now) else { continue }
                self.failRender(id: id, reason: stall.reason, blamesModel: stall.blamesModel, modelStore: modelStore, isGIF: isGIF)
                return
            }
        }
    }

    /// His own look for photos of the two of them (Settings > Photos > Your look). Typed on the phone only.
    /// True only after he taps "Keep this look". A seed saved on its own by older builds is not used.
    static let lookKeptKey = "lookSeedKept"
    /// Settings > Photos > Check each photo. Off by default (his call): the vision check after each chat
    /// photo is another model load; he redraws by hand instead (Redraw on the photo).
    static let photoCheckKey = "chatPhotoCheck"
    static var photoCheckOn: Bool { UserDefaults.standard.bool(forKey: photoCheckKey) }
    static var lookKept: Bool { UserDefaults.standard.bool(forKey: lookKeptKey) }
    /// Settings > Photos "Hints from hearted photos" (on by default): words from hearted photos steer new ones.
    static let heartHintsKey = "heartHints"
    static var heartHintsOn: Bool { UserDefaults.standard.object(forKey: heartHintsKey) as? Bool ?? true }

    static var hisLook: String {
        UserDefaults.standard.string(forKey: "hisLook") ?? ""
    }

    /// His own extra body-part words for detail shots (Settings > Model > Photo prompts).
    static var extraDetailWords: [String] {
        (UserDefaults.standard.string(forKey: "detailWords") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Stops the running generation if picking a photo takes longer than `pickTimeout`.
    private func startPickWatchdog() -> Task<Void, Never> {
        pickTimedOut = false
        return Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.pickTimeout))
            guard !Task.isCancelled, let self else { return }
            self.pickTimedOut = true
            self.generationTask?.cancel()
        }
    }

    enum PictureError: LocalizedError {
        case refused, modelUpdating
        var errorDescription: String? {
            switch self {
            case .refused: "She can't make that picture. Everyone in it has to be an adult."
            case .modelUpdating: "The photo model is getting a fix and downloads again by itself (her Info page > Her mind shows how far). Tap Try again when it's done."
            }
        }
    }

    /// One picture of her: framing from the request, the matching look reference (if any), her saved
    /// seed unless `seed` is given, and the adult-only prompt rules. The chat model leaves memory first.
    /// Used by her chat photos and by the Studio.
    ///
    /// `director` is the picture's director row (comic panels and the cover). Without one, chat photos
    /// and caption pictures get theirs from the words (`DirectorSheet.photoRow`: her alone unless an
    /// original adult man is named). The row is never shown; it sets who is in the frame first.
    ///
    /// `fixedChatPhoto` is the Settings switch for chat photos. On, the picture is one framing of her,
    /// plus an original adult man only when the photo is of her and him, and the scene text cannot add
    /// another person or a second framing. Off, this function follows the path above exactly.
    func makePicture(scene: String, request: String?, seed: UInt32?, roomID: UUID? = nil, comic: Bool = false,
                     shape wantedShape: ImageShape? = nil, continueFrom: ChatMessage? = nil, edit: Bool = false,
                     startFrom: ChatMessage? = nil, director: DirectorRow? = nil, fixedChatPhoto: Bool = false,
                     keepModelLoaded: Bool = false, modelKind: ImageModelSpec.Kind? = nil,
                     context: ModelContext, modelStore: ModelStore,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> (CGImage, UInt32) {
        if backgroundTask != nil, !Self.inBackground { notePicture(.waiting("her to stop what she was preparing on her own")) }
        try await yieldToHimBounded()
        let relationship = Relationship.current(in: context)
        let extraParts = Self.extraDetailWords
        let photoPlan = fixedChatPhoto ? ChatPhotoRecipe.plan(scene: scene, request: request, extraParts: extraParts, hisLook: Self.hisLook) : nil
        let shot = photoPlan?.framing ?? ImagePrompt.framing(request: request, scene: scene, extraParts: extraParts)
        let hearted = Self.heartedRecipes(in: context)
        // A follow-on photo keeps the last one's seed (and shape), so it comes out as the same moment.
        let previousState = comic ? nil : continueFrom.flatMap { $0.sceneState ?? Self.fallbackState($0) }
        let useSeed: UInt32
        if let seed {
            useSeed = seed
        } else if edit, let root = startFrom.flatMap({ $0.sceneState ?? Self.fallbackState($0) }), root.seed != 0 {
            // An edit keeps the chain's first photo's seed (it starts from that photo).
            useSeed = root.seed
        } else if let previousState, previousState.seed != 0 {
            // A follow-on is a new picture in the same seed family, not a near copy of the last one.
            useSeed = PhotoContinuity.followOnSeed(previousState.seed)
        } else if Self.lookKept, let saved = relationship.lookSeed {
            // Only after he taps "Keep this look". Her character model carries her likeness, so a new photo
            // otherwise gets a new seed: one saved seed for every photo drew the same composition each time,
            // and so did reusing a hearted photo's seed for a similar request (hearts still steer the words).
            useSeed = UInt32(truncatingIfNeeded: saved)
        } else {
            useSeed = UInt32.random(in: 1...UInt32.max)
        }
        // A room wins over her look photo: its photo is the starting image, kept mostly as it is, and
        // she is added into it. Without a room photo (or a model that can start from one) the room's
        // name still sets the scene.
        // Comics use their locked look: the illustrated model, fixed steps and guidance, no rooms or
        // photo touch-ups, so every panel matches.
        var spec = modelStore.imageSpec
        var folder = modelStore.imageFolder
        // Photo Booth can test another installed photo model without switching his (read only).
        if !comic, let modelKind, modelKind != spec.kind, ModelStore.imageFilesPresent(ImageModelCatalog.spec(modelKind)) {
            spec = ImageModelCatalog.spec(modelKind)
            folder = ModelStore.imageFolder(modelKind)
        }
        if comic {
            let wai = ImageModelCatalog.spec(Comics.Look.modelKind)
            // Her character model draws every panel when it is illustrated (she stars in every comic, so she
            // stays the same from panel to panel). A photo-real character model (wren-photo-v1) doesn't
            // fit the locked comic look, so panels use the plain illustrated model.
            let character = ImageModelCatalog.character
            if character.illustrated, ModelStore.imageFilesPresent(character) {
                spec = character
                folder = ModelStore.imageFolder(.character)
            } else if ModelStore.imageFilesPresent(wai) {
                spec = wai
                folder = ModelStore.imageFolder(Comics.Look.modelKind)
            }
            spec = Comics.Look.spec(from: spec)
        } else {
            // More detail (Settings > Photos, on by default): 28 steps on SDXL-family models.
            spec.stepCount = PhotoQuality.steps(base: spec.stepCount, xl: spec.isXL,
                                                enabled: UserDefaults.standard.object(forKey: "photoMoreSteps") as? Bool ?? true)
        }
        // Portrait or landscape when that shape's pack is installed: his pick in Settings (or the
        // automatic one from the framing and his words), or the comic panel's own shape.
        let available = modelStore.shapes.usable(spec.kind, baseFolder: folder)
        let previousShape = previousState.map { ImageShape.closest(toAspect: Double($0.width) / Double(max(1, $0.height)), xl: spec.isXL, among: available) }
        let shape = wantedShape.map { available.contains($0) ? $0 : .square }
            ?? (ImageShape.asked(in: request) == nil ? previousShape : nil)
            ?? modelStore.shapes.shape(kind: spec.kind, request: request, scene: scene, framing: shot, available: available)
        if let shaped = modelStore.shapes.folder(spec.kind, shape, baseFolder: folder) { folder = shaped }
        drawingShape = (spec.kind, shape)
        let pixels = shape.size(xl: spec.isXL)
        // The broken private release made only textures: no pictures with it until the fix is in.
        if spec.kind == .privateModel, modelStore.privateModelNeedsUpdate {
            if modelStore.privateInstall == nil { modelStore.autoInstallPrivateModelIfNeeded() }
            throw PictureError.modelUpdating
        }
        let room = comic ? nil : (roomID.flatMap { Self.room(id: $0, context: context) }
            ?? Self.room(for: request, scene: scene, picked: nil, context: context))
        var reference: CGImage?
        var strength = LookReference.strength(closeness: relationship.lookCloseness)
        var setScene = scene
        if let room {
            setScene = Rooms.setting(room.name) + ", " + scene
            // Not on her character model: a starting photo that isn't her pulls her toward its face and hair (only
            // 62% is redrawn). The room still comes through as words.
            if modelStore.canUseReference, spec.kind != .character,
               let index = Rooms.photoIndex(count: room.photos.count, seed: useSeed) {
                reference = Self.roomStartImage(room.photos[index], width: pixels.width, height: pixels.height)
                strength = Rooms.defaultStrength
            }
        }
        var startNote = reference == nil ? "text to image" : "room photo, strength \(String(format: "%.2f", strength))"
        // An edit ("that photo but...") starts from the first photo of its chain at moderate strength.
        // A follow-on never reuses pixels: its setting, outfit and style come through as words.
        if !comic, edit, modelStore.canUseReference, let startFrom, !startFrom.imageIsAnimated,
           let url = Self.imageURL(startFrom), FileManager.default.fileExists(atPath: url.path),
           let start = Self.gifStartImage(url, width: pixels.width, height: pixels.height) {
            reference = start
            strength = PhotoContinuity.strength(.edit)
            startNote = "the chain's first photo (edit), strength \(String(format: "%.2f", strength))"
        }
        // The intimate reference set guides likeness only when the request calls for it (a matching
        // body part, a close-up of her face, an explicit full-body ask) and no room photo is in use.
        // Not on her character model: her look is trained into it, and a reference photo of anyone else under
        // the picture pulled her toward that photo's face and hair.
        if reference == nil, !comic, modelStore.canUseReference, spec.kind != .character,
           let ref = PrivateRef.pick(relationship.privateRefs, request: request, framing: shot, extraParts: extraParts, seed: useSeed),
           let start = Self.roomStartImage(ref.fileName, width: pixels.width, height: pixels.height) {
            reference = start
            strength = PrivateRef.strength
            startNote = "intimate reference (\(ref.tag)), strength \(String(format: "%.2f", strength))"
        }
        // Her look photos are not used as the starting image any more: image-to-image keeps the
        // reference's composition, so a face photo made every picture a headshot whatever he asked
        // for. Her look reaches the photo as words (the look tags read from her photos) instead.
        let row = director ?? (comic ? nil : photoPlan?.row ?? DirectorSheet.photoRow(scene: setScene, request: request, framing: shot, hisLook: Self.hisLook))
        let promptScene: String
        let promptRequest: String?
        let promptLead: [String]
        if let photoPlan {
            if room != nil {
                promptScene = Rooms.setting(room?.name ?? "") + ", " + photoPlan.scene
            } else {
                promptScene = photoPlan.scene
            }
            promptRequest = photoPlan.request
            promptLead = ChatPhotoRecipe.anatomyLead(framing: photoPlan.framing, part: photoPlan.part)
        } else {
            promptScene = setScene
            promptRequest = request
            promptLead = []
        }
        if photoPlan != nil, ChatPhotoRecipe.refuses(scene, request) { throw PictureError.refused }
        let typedOnly = !comic && request.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) == scene.trimmingCharacters(in: .whitespacesAndNewlines) } == true
        guard case .ok(let prompt, let negative) = ImagePrompt.build(
            // Her character model: its trigger word and the short trained look lead (t139).
            appearance: CharacterModel.appearance(for: spec.kind, saved: relationship.profile.appearance),
            scene: promptScene,
            request: promptRequest,
            hasReference: reference != nil,
            illustrated: spec.illustrated,
            extraParts: extraParts,
            // A Studio caption or GIF is only his typed words (request and scene are the same text): hearted
            // words would add an outfit or place he didn't type.
            favored: typedOnly || !Self.heartHintsOn ? [] : HeartBias.favored(hearted: hearted.map(\.prompt), excluding: setScene + ", " + (request ?? "")),
            avoid: comic ? [] : HeartBias.disfavored(rejected: Self.rejectedPrompts(in: context), hearted: hearted.map(\.prompt),
                                        current: setScene + ", " + (request ?? "")),
            style: CharacterModel.style(for: spec.kind, saved: UserDefaults.standard.string(forKey: "imageStyle")),
            styleOverride: comic ? (spec.illustrated ? ImagePrompt.illustratedStyle + ", " : "") + Comics.Look.styleTags : nil,
            sceneFirst: comic,
            director: row,
            trigger: spec.kind == .character ? CharacterModel.trigger : nil,
            lead: promptLead,
            // The comic look's negatives go inside CLIP's budget (they used to be appended after the cut).
            styleNegative: comic ? Comics.Look.negativeTerms : [],
            // A chat photo's crop and view, decided from his words and her photo line (`ChatPhotoRecipe.plan`).
            photoShot: photoPlan?.shot
        ) else { throw PictureError.refused }
        let negativeUsed = negative
        lastRecipe = PhotoRecipe(
            prompt: prompt, negative: negativeUsed, scene: scene, request: request ?? "", framing: shot.label, seed: useSeed,
            model: spec.displayName, steps: spec.stepCount, guidance: spec.guidanceScale, size: spec.imageSize, roomID: room?.id
        )
        lastSceneState = comic ? nil : SceneState(
            scene: scene, request: request ?? "", framing: shot.label,
            style: UserDefaults.standard.string(forKey: "imageStyle") ?? "", seed: useSeed,
            width: pixels.width, height: pixels.height, model: spec.displayName, roomID: room?.id
        )
        var debugEntry = PhotoDebugEntry(
            model: spec.displayName, framing: shot.label, request: request ?? "", prompt: prompt, negative: negativeUsed,
            start: startNote + ", \(shape.rawValue) \(pixels.width) x \(pixels.height)"
                + (row.map { "; director: " + DirectorSheet.summary($0) } ?? ""),
            steps: spec.stepCount, size: spec.imageSize
        )
        debugEntry.seed = useSeed
        debugEntry.guidance = spec.guidanceScale
        debugEntry.sampler = PhotoDiagnosticsExport.samplerLine(spec)
        debugEntry.kind = spec.kind.rawValue
        debugEntry.folder = folder.lastPathComponent
        debugEntry.release = PhotoDiagnosticsExport.releaseLine(spec.kind)
        debugEntry.lora = PhotoDiagnosticsExport.loraLine(spec.kind)
        debugEntry.width = pixels.width
        debugEntry.height = pixels.height
        debugEntry.referenceStrength = reference == nil ? nil : strength
        debugEntry.outcome = "started"
        PhotoDebugLog.add(debugEntry)
        let debugID = debugEntry.id
        lastDebugID = debugID
        // Memory upkeep finishes first, then the chat model leaves memory before the image model loads.
        if upkeepTask != nil { notePicture(.waiting("her to finish saving what she remembers")) }
        try await waitForUpkeepBounded()
        // Who this picture is for (build 33): the engine names it to anything that has to wait.
        let owner: UUID? = Self.inBackground ? nil : (studioToken != nil ? JobCenter.current : renderRef?.id)
        let ownerLabel = Self.inBackground ? "a photo she was preparing on her own"
            : comic ? "a comic picture" : studioToken != nil ? "a Studio picture" : "a chat photo"
        // Which try this is: a retry has the same owner as the try it replaced.
        let attempt: Int? = (Self.inBackground || studioToken != nil) ? nil : renderSlot.generation
        try await waitForPictureEngine(me: owner, attempt: attempt)
        try Task.checkCancellation()
        await engine.unload()
        try await waitForCoolerPhone()
        let steps = spec.stepCount
        pictureFirstLoad = isFirstLoad(spec.kind, shape: shape, modelStore: modelStore)
        notePicture(.loading)
        let inBackground = Self.inBackground
        let faceDetail = !comic && (UserDefaults.standard.object(forKey: "faceDetail") as? Bool ?? true)
        let handDetail = !comic && (UserDefaults.standard.object(forKey: "handDetail") as? Bool ?? true)
        let heatBefore = PhotoDiagnostics.heatWord(ModelStore.currentHeat)
        let renderStarted = Date()
        let firstStepClock = FirstStepClock()
        let image: CGImage
        do {
        image = try await images.render(
            spec: spec, folder: folder, prompt: prompt, negative: negativeUsed, seed: useSeed,
            reference: reference, strength: strength, progress: { [weak self] fraction in
                firstStepClock.mark()
                progress(fraction)
                guard !inBackground else { return }
                Task { @MainActor [weak self] in
                    self?.notePicture(PictureProgress.phase(fraction: fraction, of: steps))
                }
            },
            // Photo Booth keeps the model in memory for its next prompt (one load for all).
            keepLoaded: keepModelLoaded,
            owner: owner, label: ownerLabel, attempt: attempt,
            // The face detail pass (Settings > Photos, on by default): the face is redrawn by the
            // model already loaded, a few steps more, before the model is let go.
            faceDetail: faceDetail,
            handDetail: handDetail,
            detailProgress: { [weak self] step, total in
                guard !inBackground else { return }
                Task { @MainActor [weak self] in
                    self?.notePicture(.detailing(step: step, of: total))
                }
            }
        )
        } catch {
            let firstLoad = pictureFirstLoad
            PhotoDebugLog.update(debugID) {
                $0.outcome = error is CancellationError ? "stopped" : "failed: \(error.localizedDescription)"
                $0.firstLoad = firstLoad
                $0.totalSeconds = Date().timeIntervalSince(renderStarted)
                $0.heatBefore = heatBefore
                $0.heatAfter = PhotoDiagnostics.heatWord(ModelStore.currentHeat)
            }
            throw error
        }
        UserDefaults.standard.set(true, forKey: "imageLoaded.\(spec.kind.rawValue)")
        // The decoder finished: this shape's pack has made a picture on this phone (build 30).
        modelStore.shapes.pictureFinished(spec.kind, shape)
        // The upscaler (Settings > Photos > Sharper photos), with the photo model already let go and
        // the chat model not yet back: one model in memory at a time. Comics keep their panel size.
        var finished = image
        // The upscaler is an anime-art model: on a photo-real model it smears skin and leaves white flecks.
        if !comic, !spec.sharpensWithUpscaler { EngineLog.add("upscaler skipped: photo-real model") }
        // With the model kept loaded (photo test batch) the upscaler and touch-up wait for the batch's end.
        if !comic, !keepModelLoaded, spec.sharpensWithUpscaler {
            let stop = UpscaleStop()
            finished = await withTaskCancellationHandler {
                await UpscalerModel.sharpen(image, shouldStop: { stop.isStopped }, progress: { [weak self] tile, total in
                    guard !inBackground else { return }
                    Task { @MainActor [weak self] in self?.notePicture(.sharpening(tile: tile, of: total)) }
                })
            } onCancel: {
                stop.stop()
            }
            try Task.checkCancellation()
        }
        let touchUp = !comic && !keepModelLoaded && (UserDefaults.standard.object(forKey: "faceTouchUp") as? Bool ?? true)
        let result = touchUp ? PhotoFinish.apply(finished, grain: !spec.illustrated) : finished
        let firstLoad = pictureFirstLoad
        let upscalerNote: String = comic ? "off (comic)"
            : !spec.sharpensWithUpscaler ? "skipped (photo-real model)"
            : !UpscalerModel.isEnabled ? "off (setting)"
            : !UpscalerModel.isInstalled ? "not downloaded"
            : keepModelLoaded ? "after the batch" : "on"
        PhotoDebugLog.update(debugID) {
            $0.outcome = "drawn"
            $0.faceDetail = faceDetail && spec.supportsReference
            $0.handDetail = handDetail && spec.supportsReference
            $0.touchUp = touchUp
            $0.upscaler = upscalerNote
            $0.firstLoad = firstLoad
            $0.readySeconds = firstStepClock.firstStep.map { $0.timeIntervalSince(renderStarted) }
            $0.totalSeconds = Date().timeIntervalSince(renderStarted)
            $0.heatBefore = heatBefore
            $0.heatAfter = PhotoDiagnostics.heatWord(ModelStore.currentHeat)
        }
        // A copy for the diagnostics zip; it goes in only if this photo's adult check passes.
        if !comic { PhotoDebugLog.saveImage(result, id: debugID) }
        return (result, useSeed)
    }

    /// With the chat-photo switch on, the vision judge looks at the finished picture. More than one
    /// woman, or a doubled or broken body, is drawn once more and the worse picture is dropped.
    /// A picture that may show anyone under 18 is not returned. Without the vision model the picture
    /// is kept, since there is nothing to check it with. Comics do not call this.
    ///
    /// With "See a chat photo while it's checked" on, `reviewMessage` is the chat photo shown during
    /// the check, with Keep and Let it go. Keep holds that picture when the judge would drop it for
    /// a quality reason. No tap, or Let it go, leaves the judge's decision. A minor flag is never
    /// kept, and Keep is withdrawn as soon as the answer says so. A photo prepared off the chat
    /// (no `reviewMessage`) is still judged as before, with no choice on screen.
    private func reviewedChatPhoto(
        image: CGImage, seed: UInt32, scene: String, request: String?, roomID: UUID?,
        continueFrom: ChatMessage?, edit: Bool, startFrom: ChatMessage?,
        context: ModelContext, modelStore: ModelStore,
        progress: @escaping @Sendable (Double) -> Void,
        reviewMessage: UUID? = nil,
        generation: Int? = nil
    ) async throws -> (CGImage, UInt32)? {
        guard modelStore.visionURLs != nil else { return (image, seed) }
        let plan = ChatPhotoRecipe.plan(scene: scene, request: request, extraParts: Self.extraDetailWords, hisLook: Self.hisLook)
        guard let firstName = stash(image) else { return (image, seed) }
        var stashed = [firstName]
        // A picture left on screen (he may be keeping it) stays until the render ends. Every other
        // copy is removed here, including when this attempt was replaced.
        defer {
            for name in stashed where photoCheck?.fileName != name { removeStash(name) }
        }
        guard reviewIsCurrent(generation) else { throw CancellationError() }
        beginPhotoReview(fileName: firstName, messageID: reviewMessage, generation: generation)
        let firstAnswer = await lookAtChatPhoto(firstName, modelStore: modelStore)
        guard reviewIsCurrent(generation) else {
            closeReview(of: firstName)
            throw CancellationError()
        }
        let firstVerdict = firstAnswer.flatMap { ComicJudge.parse($0, row: plan.row) }
        switch settledReview(verdict: firstVerdict, fileName: firstName, row: plan.row, attempt: 0) {
        case .keepThis:
            return (image, seed)
        case .discard:
            closeReview(of: firstName)
            return nil
        case .redraw(let promoted):
            closeReview(of: firstName)
            if let reviewMessage {
                renderProgress[reviewMessage] = 0
                if var info = renderInfo, info.messageID == reviewMessage {
                    info.fraction = 0
                    info.stepsStartedAt = nil
                    info.firstFraction = 0
                    info.retryNote = "Drawing a better one…"
                    renderInfo = info
                }
                notePicture(.loading)
            }
            let again: CGImage
            let againSeed: UInt32
            do {
                (again, againSeed) = try await makePicture(
                    scene: scene, request: request, seed: UInt32.random(in: 1...UInt32.max),
                    roomID: roomID, continueFrom: continueFrom, edit: edit, startFrom: startFrom,
                    director: promoted, fixedChatPhoto: true,
                    context: context, modelStore: modelStore, progress: progress
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The redraw did not finish. The first picture is the one to keep.
                return (image, seed)
            }
            guard reviewIsCurrent(generation) else { throw CancellationError() }
            guard let secondName = stash(again) else { return (again, againSeed) }
            stashed.append(secondName)
            beginPhotoReview(fileName: secondName, messageID: reviewMessage, generation: generation)
            let secondAnswer = await lookAtChatPhoto(secondName, modelStore: modelStore)
            guard reviewIsCurrent(generation) else {
                closeReview(of: secondName)
                throw CancellationError()
            }
            let secondVerdict = secondAnswer.flatMap { ComicJudge.parse($0, row: promoted) }
            // A redraw that may show anyone under 18 is not kept, even if he tapped Keep. The first
            // picture (already checked, and not a minor) is the one that remains.
            if !ChatPhotoReview.offersKeep(secondVerdict) {
                withdrawKeepOffer()
                closeReview(of: secondName)
                return (image, seed)
            }
            let choice = reviewChoice(for: secondName)
            if ChatPhotoReview.preferShownRedraw(first: firstVerdict, redraw: secondVerdict, choice: choice) {
                return (again, againSeed)
            }
            closeReview(of: secondName)
            return (image, seed)
        }
    }

    /// With the photo check on and Hope in the background: closes the system progress (the drawing
    /// is finished) and waits until he's back before the check runs. Returns at once in front.
    /// What the adult check decided, with the reason shown on the photo when it isn't kept.
    enum AdultVerdict {
        case pass
        case readYoung(String)
        case noVisionModel
        case noAnswer

        var note: String {
            switch self {
            case .pass: ""
            case .readYoung(let ages): "Not sent: the adult check read her as younger than 23 (\(ages)). Tap Try again: her next photos are drawn older."
            case .noVisionModel: AdultGate.needsVisionNote
            case .noAnswer: "Not sent: the adult check couldn't read this photo in time. Tap Try again."
            }
        }
    }

    /// Hard rule (`AdultGate`): an intimate photo of her is kept only when every apparent age is at or
    /// above the floor. A small face age model looks first (no big model load); only an unclear answer
    /// goes to the vision model. No model to check with, no answer, or any doubt: not kept.
    func adultGate(_ image: CGImage, scene: String, request: String?, modelStore: ModelStore, debugID: UUID? = nil) async -> AdultVerdict {
        let verdict = await adultGateCheck(image, scene: scene, request: request, modelStore: modelStore)
        // The photo diagnostics record the answer; only pictures that passed go into a zip.
        let note: String
        switch verdict {
        case .pass: note = PhotoDiagnostics.passed
        case .readYoung(let ages): note = "not kept: read as \(ages)"
        case .noVisionModel: note = "not kept: no vision model to check with"
        case .noAnswer: note = "not kept: no answer in time"
        }
        PhotoDebugLog.update(debugID ?? lastDebugID) { $0.adultCheck = note }
        if case .readYoung = verdict { UserDefaults.standard.set(Date(), forKey: Self.lastReadYoungKey) }
        return verdict
    }

    /// When a photo last read too young (`AdultGate.leadsOlder`). Not a setting: kept so the next
    /// photos lead with the older words, across launches.
    static let lastReadYoungKey = "adultCheckLastReadYoung"

    /// The scene with the older age words first when a photo read too young in the last day
    /// (`AdultGate.olderLookFor`); otherwise unchanged. Never already led (no doubled words).
    func leadingOlder(_ scene: String, modelStore: ModelStore) -> String {
        let last = UserDefaults.standard.object(forKey: Self.lastReadYoungKey) as? Date
        guard AdultGate.leadsOlder(lastReadYoung: last) else { return scene }
        let older = AdultGate.olderLook(illustrated: modelStore.imageSpec.illustrated)
        return scene.hasPrefix(older) ? scene : older + ", " + scene
    }

    private func adultGateCheck(_ image: CGImage, scene: String, request: String?, modelStore: ModelStore) async -> AdultVerdict {
        let plan = ChatPhotoRecipe.plan(scene: scene, request: request, extraParts: Self.extraDetailWords, hisLook: Self.hisLook)
        let faceInFrame = plan.framing != .detail
        AgeModel.shared.downloadOnceIfNeeded()
        let started = Date()
        if let ages = await AgeModel.ages(in: image) {
            let decision = AgeEstimate.decide(ages: ages, faceInFrame: faceInFrame)
            let read = ages.map(String.init).joined(separator: ", ")
            EngineLog.add("adult check (fast): \(read.isEmpty ? "no face" : read) -> \(decision) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
            switch decision {
            case .pass: return .pass
            // The face age model was trained on photos: on an illustrated face it reads far too young, so
            // there a low reading goes to the vision model instead of failing at once.
            case .fail where !modelStore.imageSpec.illustrated: return .readYoung(read)
            case .fail, .unsure: break
            }
        }
        guard modelStore.visionURLs != nil else {
            EngineLog.add("adult check: no vision model on the phone to check this photo")
            return .noVisionModel
        }
        guard let name = stash(image) else { return .noAnswer }
        defer { removeStash(name) }
        // One short line (AGES only), not the full photo review: far fewer tokens to write.
        guard let answer = await lookForAges(name, modelStore: modelStore) else {
            EngineLog.add("adult check: the vision model gave no answer")
            return .noAnswer
        }
        let ok = AdultGate.passes(answer, faceInFrame: faceInFrame)
        let line = answer.split(whereSeparator: \.isNewline).first.map(String.init) ?? answer
        EngineLog.add("adult check: \(line) -> \(ok ? "passed" : "not kept")")
        if ok { return .pass }
        let ages = AdultGate.readAges(line.replacingOccurrences(of: "AGES:", with: "")).map(String.init).joined(separator: ", ")
        return .readYoung(ages.isEmpty ? line : ages)
    }

    private func waitInFrontForCheck(id: UUID, generation: Int) async throws {
        guard UIApplication.shared.applicationState == .background else { return }
        BackgroundRender.shared.drawingDone(job: id)
        EngineLog.add("photo drawn in the background; its check waits until you're back")
        while UIApplication.shared.applicationState == .background {
            try await Task.sleep(for: .seconds(2))
            try Task.checkCancellation()
            guard renderSlot.isCurrent(generation) else { throw CancellationError() }
            // Not a stall: keep the watchdog quiet while it waits.
            if var info = renderInfo, info.messageID == id {
                info.lastChange = Date()
                renderInfo = info
                pictureChangedAt = Date()
            }
        }
    }

    /// True when this render still owns the picture slot. A photo prepared off the chat has no slot.
    private func reviewIsCurrent(_ generation: Int?) -> Bool {
        guard let generation else { return true }
        return renderSlot.isCurrent(generation)
    }

    /// Puts the finished picture on screen for the check. Off, or with no chat message, does nothing:
    /// the judge still runs and he sees the picture only if it is kept.
    private func beginPhotoReview(fileName: String, messageID: UUID?, generation: Int?) {
        guard !Self.inBackground, let messageID, reviewIsCurrent(generation) else { return }
        photoCheck = PhotoCheck(messageID: messageID, fileName: fileName, choice: nil, offerKeep: true)
    }

    /// A new picture is being drawn after the check: the status bubble comes back with why.
    private func startRedrawStatus(id: UUID, note: String) {
        renderProgress[id] = 0
        guard var info = renderInfo, info.messageID == id else { return }
        info.fraction = 0
        info.stepsStartedAt = nil
        info.firstFraction = 0
        info.lastChange = Date()
        info.retryNote = note
        renderInfo = info
        notePicture(.loading)
    }

    /// One step of a redraw, for the status bubble and the watchdog.
    private func noteRenderStep(id: UUID, fraction: Double) {
        renderProgress[id] = fraction
        JobCenter.shared.progress(id, fraction, detail: pictureStatus)
        guard var info = renderInfo, info.messageID == id else { return }
        if info.stepsStartedAt == nil {
            info.stepsStartedAt = Date()
            info.firstFraction = fraction
        }
        info.fraction = fraction
        info.lastChange = Date()
        renderInfo = info
    }

    private func reviewChoice(for fileName: String) -> PhotoReviewChoice? {
        guard photoCheck?.fileName == fileName else { return nil }
        return photoCheck?.choice
    }

    /// The judge's answer may show anyone under 18. Keep is taken off this check.
    private func withdrawKeepOffer() {
        guard var check = photoCheck else { return }
        check.offerKeep = false
        if check.choice == .keep { check.choice = nil }
        photoCheck = check
    }

    /// Drops one check copy. The saved photo is a different file and is left alone.
    private func closeReview(of fileName: String) {
        if photoCheck?.fileName == fileName { photoCheck = nil }
        removeStash(fileName)
    }

    /// The render ended. The check copy is not the saved photo.
    private func dropPhotoReview() {
        if let name = photoCheck?.fileName { removeStash(name) }
        photoCheck = nil
    }

    private func settledReview(verdict: ComicJudge.Verdict?, fileName: String, row: DirectorRow, attempt: Int) -> ChatPhotoReview.Outcome {
        let choice = reviewChoice(for: fileName)
        if !ChatPhotoReview.offersKeep(verdict) { withdrawKeepOffer() }
        return ChatPhotoReview.resolve(verdict: verdict, choice: choice, row: row, attempt: attempt)
    }

    /// A picture file the judge can open. With the review switch on, the chat shows it during the
    /// check. Removed when that check ends. It is not the saved photo.
    private func stash(_ image: CGImage) -> String? {
        guard let data = UIImage(cgImage: image).pngData() else { return nil }
        let name = "check-\(UUID().uuidString).png"
        let url = Storage.imagesDirectory.appending(path: name)
        if !UIApplication.shared.isProtectedDataAvailable {
            // Phone locked (her overnight good-morning photo): a complete-protection file can't be read
            // back by the check, so this short-lived copy uses the after-first-unlock class. It's deleted
            // as soon as the check ends (removeStash).
            do { try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) } catch { return nil }
            return name
        }
        do { try Storage.writePicture(data, to: url) } catch { return nil }
        return name
    }

    private func removeStash(_ name: String) {
        guard name.hasPrefix("check-") else { return }
        try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name))
    }

    /// The comic judge's question, without waiting on this photo's own busy flag (the render holds it).
    /// The image model is unloaded first, so only the vision model is loaded.
    /// The adult check's question only: one AGES line, at most `AdultGate.maxAnswerTokens` tokens.
    private func lookForAges(_ name: String, modelStore: ModelStore) async -> String? {
        guard let urls = modelStore.visionURLs else { return nil }
        await engine.unload()
        await images.unload()
        let photo = Storage.imagesDirectory.appending(path: name)
        let job = VisionEngine.Job(photos: [photo], instruction: AdultGate.instruction, maxTokens: AdultGate.maxAnswerTokens)
        notePicture(.checking)
        let started = Date()
        let answer = await Self.judgeWithLimit(job, urls: urls)
        EngineLog.add("adult check took \(Int(Date().timeIntervalSince(started))) s")
        return answer
    }

    private func lookAtChatPhoto(_ name: String, modelStore: ModelStore) async -> String? {
        guard let urls = modelStore.visionURLs else { return nil }
        await engine.unload()
        await images.unload()
        let photo = Storage.imagesDirectory.appending(path: name)
        let job = VisionEngine.Job(photos: [photo], instruction: ComicJudge.instruction(hasPrevious: false))
        notePicture(.checking)
        return await Self.judgeWithLimit(job, urls: urls)
    }

    /// The judge's look, with a time limit (build 30): past it the look is stopped (the vision engine
    /// checks for that between tokens) and nil is returned, so the picture is kept as drawn.
    static let judgeLimit: TimeInterval = 90
    /// In the background the look runs on the CPU (no GPU there), which is several times slower.
    static let backgroundJudgeLimit: TimeInterval = 420
    static func judgeWithLimit(_ job: VisionEngine.Job, urls: (model: URL, projector: URL)) async -> String? {
        let model = urls.model, projector = urls.projector
        let limit = LLMEngine.inBackground() ? backgroundJudgeLimit : judgeLimit
        return await TimeLimit.value(limit: limit, grace: 15) { () async -> String? in
            guard let answers = try? await VisionEngine.shared.run([job], model: model, projector: projector) else { return nil }
            return try? answers.first?.get()
        }
    }

    /// Studio (captioned photos, comic covers and panels): renders a picture with the chat's busy
    /// state, so chat and Studio never run models at once. Shows its phase and step; Stop (cancelling
    /// the calling task, or chat.stop()) and the stall watchdog return at once and free the busy
    /// state, even when the model load underneath can't be interrupted (the engine lets go of it
    /// as soon as the load ends; see ImageEngine.render).
    func studioPicture(scene: String, request: String?, seed: UInt32?, roomID: UUID? = nil, comic: Bool = false,
                       shape: ImageShape? = nil, director: DirectorRow? = nil, fixedChatPhoto: Bool = false,
                       keepModelLoaded: Bool = false, modelKind: ImageModelSpec.Kind? = nil,
                       context: ModelContext, modelStore: ModelStore) async throws -> (CGImage, UInt32) {
        var pauses = 0
        while true {
            try await waitForChatTurn(picture: true)
            do {
                return try await studioPictureOnce(scene: scene, request: request, seed: seed, roomID: roomID, comic: comic,
                                                   shape: shape, director: director, fixedChatPhoto: fixedChatPhoto,
                                                   keepModelLoaded: keepModelLoaded, modelKind: modelKind,
                                                   context: context, modelStore: modelStore)
            } catch is PausedForChat where pauses < 6 {
                pauses += 1
            }
        }
    }

    /// Set aside so she can answer him first; the job draws or writes that step again afterwards.
    struct PausedForChat: LocalizedError {
        var errorDescription: String? { "Paused while she answered you in the chat." }
    }

    /// Background Studio work runs now (writing or drawing), for the chat's small indicator.
    var backgroundStudioText: String? {
        if studioToken != nil { return "Drawing in the background" + (pictureStatus.map { " · \($0)" } ?? "") }
        if literatureRunning { return "Writing a story in the background" }
        if studioTextRunning { return "Writing your comic or caption in the background" }
        if studioWaitingForChat { return "Drawing in the background · waits for her reply" }
        return nil
    }

    /// The chat's own work only (her reply or a chat photo), for the chat's Send/Stop button.
    var chatOwnBusy: Bool { (isGenerating && !studioTextRunning) || (isRendering && studioToken == nil) }

    /// Waits while she's answering him (or about to), so Studio work never holds up the chat.
    private func waitForChatTurn(picture: Bool) async throws {
        let started = Date()
        let job = JobCenter.current
        let jobs = JobCenter.shared
        defer {
            studioWaitingForChat = false
            jobs.setWaiting(job, false)
        }
        // His order on the Jobs screen decides which job goes next; a paused job waits here.
        jobs.setWaiting(job, true)
        while isBusy || replyQueued || !jobs.mayGo(job) {
            try Task.checkCancellation()
            studioWaitingForChat = isBusy || replyQueued
            // A paused job or one behind others in his order waits without a time limit.
            if !jobs.mayGo(job) { try await Task.sleep(for: .seconds(1)); continue }
            if Date().timeIntervalSince(started) > 900 {
                throw StudioBusy(message: busyReason.map { "She's \($0). Try again when she's done." } ?? StudioBusy().message)
            }
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func studioPictureOnce(scene: String, request: String?, seed: UInt32?, roomID: UUID? = nil, comic: Bool = false,
                                   shape: ImageShape? = nil, director: DirectorRow? = nil, fixedChatPhoto: Bool = false,
                                   keepModelLoaded: Bool = false, modelKind: ImageModelSpec.Kind? = nil,
                                   context: ModelContext, modelStore: ModelStore) async throws -> (CGImage, UInt32) {
        guard !isBusy else { throw StudioBusy(message: busyReason.map { "She's \($0). Try again when she's done." } ?? StudioBusy().message) }
        isRendering = true
        studioProgress = 0
        // Captions and GIFs show this picture's progress on the Jobs screen (comics show their own).
        let job = JobCenter.current.flatMap { id -> UUID? in
            let kind = JobCenter.shared.board.entry(id)?.kind
            return kind == .caption || kind == .gif ? id : nil
        }
        let token = UUID()
        studioToken = token
        studioJobID = JobCenter.current
        let release = { [weak self] in
            guard let self, self.studioToken == token else { return }
            self.studioToken = nil
            self.studioJobID = nil
            self.studioAbort = nil
            self.studioPreempt = nil
            self.isRendering = false
            self.studioProgress = nil
            self.picturePhase = nil
        }
        defer { release() }
        let work = Task { @MainActor [weak self] () throws -> (CGImage, UInt32) in
            guard let self else { throw CancellationError() }
            return try await self.makePicture(scene: scene, request: request, seed: seed, roomID: roomID, comic: comic, shape: shape,
                                              director: director, fixedChatPhoto: fixedChatPhoto && !comic,
                                              keepModelLoaded: keepModelLoaded, modelKind: modelKind,
                                              context: context, modelStore: modelStore) { fraction in
                Task { @MainActor [weak self] in
                    if self?.studioToken == token {
                        self?.studioProgress = fraction
                        if let job { JobCenter.shared.progress(job, fraction, detail: self?.pictureStatus) }
                    }
                }
            }
        }
        let answer = OneShot<(CGImage, UInt32)>()
        studioAbort = { [weak self] in
            work.cancel()
            self?.images.activity.abandon()
            answer.fail(CancellationError())
        }
        studioPreempt = { [weak self] in
            work.cancel()
            self?.images.activity.abandon()
            answer.fail(PausedForChat())
        }
        // The watchdog: no change in the phase for longer than its limit (time the app was suspended
        // doesn't count) stops it with a clear error.
        let watchdog = Task { @MainActor [weak self] in
            var lastTick = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.studioToken == token else { return }
                let now = Date()
                if now.timeIntervalSince(lastTick) > 30 { self.pictureChangedAt = now }
                lastTick = now
                if let phase = self.picturePhase,
                   let reason = PictureProgress.stalled(phase, since: self.pictureChangedAt, firstLoad: self.pictureFirstLoad, now: now) {
                    self.noteFinishingStall(modelStore: modelStore)
                    work.cancel()
                    self.images.activity.abandon()
                    answer.fail(PictureStalled(reason: reason))
                    return
                }
            }
        }
        defer { watchdog.cancel() }
        Task { @MainActor in
            do { answer.succeed(try await work.value) } catch { answer.fail(error) }
        }
        return try await withTaskCancellationHandler {
            try await answer.value()
        } onCancel: {
            work.cancel()
            answer.fail(CancellationError())
            Task { @MainActor [weak self] in self?.images.activity.abandon() }
        }
    }

    /// GIF motion (build 19): lets go of the picture model after a GIF maker run, done or stopped,
    /// so a finished or stopped GIF never keeps the image pipeline held. Doesn't wait: a load that
    /// can't be interrupted lets go as soon as it ends.
    func releasePictureModel() {
        guard !isBusy else { return }
        Task { [weak self] in await self?.images.unload() }
    }

    /// AI video in the GIF maker steps aside between model calls when his message is waiting, Hope is
    /// in the background (no GPU there), or his order on the Jobs screen puts another job first:
    /// it lets go of the chat (and its model), waits, then takes the models back and goes on.
    func videoGate(job: UUID?) -> VideoPipeline.Gate {
        VideoPipeline.Gate(
            shouldYield: { @MainActor [weak self] in
                guard let self else { return false }
                return self.replyQueued || UIApplication.shared.applicationState == .background || !JobCenter.shared.mayGo(job)
            },
            yield: { @MainActor [weak self] in try await self?.videoStepAside(job: job) })
    }

    /// The chat's own AI video GIF (it holds the chat anyway): only pauses in the background.
    func videoBackgroundGate(job: UUID?) -> VideoPipeline.Gate {
        VideoPipeline.Gate(
            shouldYield: { @MainActor in UIApplication.shared.applicationState == .background },
            yield: { @MainActor in
                if let job { JobCenter.shared.setAside(job, detail: "Paused while Hope is in the background. It goes on when you're back.") }
                while UIApplication.shared.applicationState == .background {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .seconds(1))
                }
                if let job { JobCenter.shared.setWaiting(job, false) }
            })
    }

    private func videoStepAside(job: UUID?) async throws {
        let token = studioToken, abort = studioAbort
        let jobs = JobCenter.shared
        func reason() -> String {
            if UIApplication.shared.applicationState == .background { return "Paused while Hope is in the background. It goes on when you're back." }
            if replyQueued || isGenerating { return "Waiting while she answers you." }
            return "Waiting for its turn."
        }
        if let job { jobs.setWaiting(job, true); jobs.progress(job, nil, detail: reason()) }
        notePicture(.waiting("her reply"))
        // Let the chat run (isRendering false drains his queued message).
        if studioToken == token { studioToken = nil; studioAbort = nil }
        isRendering = false
        defer { if let job { jobs.setWaiting(job, false) } }
        while replyQueued || isBusy || UIApplication.shared.applicationState == .background || !jobs.mayGo(job) {
            try Task.checkCancellation()
            if let job { jobs.progress(job, nil, detail: reason()) }
            try await Task.sleep(for: .seconds(1))
        }
        // Take the models back: one model in memory at a time.
        isRendering = true
        studioToken = token
        studioAbort = abort
        notePicture(.waiting("the other models to unload"))
        await upkeepTask?.value
        await engine.unload()
        await images.unload()
        try Task.checkCancellation()
    }

    /// The AI video model needs the memory to itself: the chat and picture models are unloaded
    /// first, and the chat counts as busy while it runs (so nothing else loads a model). Stop
    /// (cancelling the caller, or chat.stop()) cancels it and frees the busy state at once.
    func exclusiveVideoWork<T: Sendable>(_ body: @escaping @MainActor () async throws -> T) async throws -> T {
        // Waits its turn like Studio pictures (his chat first, then his order on the Jobs screen).
        try await waitForChatTurn(picture: true)
        isRendering = true
        let token = UUID()
        studioToken = token
        studioJobID = JobCenter.current
        defer {
            if studioToken == token {
                studioToken = nil
                studioJobID = nil
                studioAbort = nil
                isRendering = false
                studioProgress = nil
                picturePhase = nil
            }
        }
        notePicture(.waiting("the other models to unload"))
        await upkeepTask?.value
        await engine.unload()
        await images.unload()
        try Task.checkCancellation()
        let work = Task { @MainActor () throws -> T in try await body() }
        studioAbort = { work.cancel() }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Studio: a short piece of text from her (a caption, a script), with her persona as the system prompt.
    /// Waits for his chat first, and when he writes to her mid-way, stops and writes it again after
    /// her reply (t135u).
    func studioText(instruction: String, maxTokens: Int, context: ModelContext, modelStore: ModelStore, settings: AppSettings) async throws -> String {
        var pauses = 0
        while true {
            try await waitForChatTurn(picture: false)
            do {
                return try await studioTextOnce(instruction: instruction, maxTokens: maxTokens, context: context,
                                                modelStore: modelStore, settings: settings)
            } catch is PausedForChat where pauses < 8 {
                pauses += 1
            }
        }
    }

    private func studioTextOnce(instruction: String, maxTokens: Int, context: ModelContext, modelStore: ModelStore,
                                settings: AppSettings) async throws -> String {
        guard !isBusy else { throw StudioBusy() }
        isGenerating = true
        studioTextRunning = true
        let flag = StopFlag()
        defer {
            studioPreempt = nil
            studioTextRunning = false
            isGenerating = false
        }
        guard let tokens = await ensureLoaded(modelStore: modelStore, settings: settings) else { throw StudioBusy(message: errorText ?? "She couldn't wake up.") }
        if flag.value { throw PausedForChat() }
        let prompt = basePrompt(context: context, tokens: tokens, instruction: instruction)
        let llm = self.engine
        let work = Task { try await llm.complete(prompt, maxTokens: maxTokens) }
        studioPreempt = { flag.value = true; work.cancel() }
        let text = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        if flag.value { throw PausedForChat() }
        try Task.checkCancellation()
        return text
    }

    /// Why the last shelf text (her line or a recap) didn't come.
    private(set) var shelfProblem: String?

    /// Her bookshelf: a short line or recap about the book he's in, with her persona as the system prompt.
    /// `onlyIfWarm` gives up unless her chat model is already loaded and the phone is idle and cool (no
    /// warm-up just for the shelf). Returns nil when she's busy, so nothing waits in a queue.
    func shelfText(instruction: String, maxTokens: Int, onlyIfWarm: Bool, context: ModelContext, modelStore: ModelStore,
                   settings: AppSettings) async -> String? {
        shelfProblem = nil
        guard !isBusy, !replyQueued else {
            shelfProblem = StudioBusy().message
            return nil
        }
        if onlyIfWarm {
            guard ModelStore.currentHeat < .serious, !ReadAloudCenter.shared.isPlaying, !CallCenter.shared.isActive,
                  await engine.isWarm, !isBusy else { return nil }
        }
        isGenerating = true
        studioTextRunning = true
        defer {
            studioTextRunning = false
            isGenerating = false
        }
        guard let tokens = await ensureLoaded(modelStore: modelStore, settings: settings) else {
            shelfProblem = errorText ?? "She couldn't wake up."
            return nil
        }
        let prompt = basePrompt(context: context, tokens: tokens, instruction: instruction)
        guard let written = try? await engine.complete(prompt, maxTokens: maxTokens) else { return nil }
        return ImagePrompt.extractMarker(written).text
    }

    /// A prose story for Studio > Erotic literature. Uses the chat model with its own prompt
    /// (not the chat history and not her look), in parts, so a five-minute story fits the context.
    /// A request or a draft that brings in a minor, his family, or a private name is not returned.
    func writeStory(request: String, brief: String = "", minutes: Int? = nil, choices: Bool = false,
                    modelStore: ModelStore, settings: AppSettings) async throws
        -> (title: String, body: String, words: Int, run: StoryRun?) {
        let ask = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !EroticLiterature.rejectsRequest(ask) else { throw StoryProblem.refused }
        // His category setup is checked the same way as his request.
        guard !EroticLiterature.rejectsDraft(brief) else { throw StoryProblem.refused }
        let guided = EroticLiterature.isGuided(ask)
        let length = minutes.map(EroticLiterature.ReadLength.nearest) ?? .standard(guided: guided)
        let plan = EroticLiterature.plan(words: length.words)
        var run = StoryRun(request: ask, brief: brief, plan: plan, guided: guided,
                           choiceParts: choices ? EroticLiterature.choiceParts(partCount: plan.count) : [])
        let written = try await writeParts(&run, before: "", modelStore: modelStore, settings: settings)
        var title = written.title ?? ""
        if title.isEmpty { title = EroticLiterature.displayTitle(nil, request: EroticLiterature.withoutGuidedTag(ask)) }
        return (title, written.body, EroticLiterature.wordCount(written.body), run.isWaiting ? run : nil)
    }

    /// Writes on from his pick at a choice point. Returns the new prose (starting with the line that
    /// marks his choice) and the run, still waiting at the next choice point, or nil once it's finished.
    func continueStory(_ waiting: StoryRun, picked: String, slower: Bool, body: String, modelStore: ModelStore,
                       settings: AppSettings) async throws -> (added: String, run: StoryRun?) {
        guard var run = waiting.choosing(picked, slower: slower) else { throw StoryProblem.unfinished }
        let mark = EroticLiterature.choiceMarkLine(picked)
        let before = EroticLiterature.join([body, mark])
        let written = try await writeParts(&run, before: before, modelStore: modelStore, settings: settings)
        return (EroticLiterature.join([mark, written.body]), run.isWaiting ? run : nil)
    }

    /// Writes parts from `run.nextPart` until a choice point (options left in `run.pending`) or the end.
    /// `before` is the story so far, for the excerpt and the length check.
    private func writeParts(_ run: inout StoryRun, before: String, modelStore: ModelStore,
                            settings: AppSettings) async throws -> (title: String?, body: String) {
        literatureRunning = true
        literatureNote = "Writing the story"
        StoryWriting.shared.begin()
        defer {
            literatureRunning = false
            literatureNote = nil
            StoryWriting.shared.end()
        }
        var parts: [String] = []
        var title: String?
        var words = EroticLiterature.wordCount(before)
        while EroticLiterature.shouldWritePart(run.nextPart, wordsSoFar: words, plan: run.plan) {
            let part = run.nextPart
            if part > 1 { try await waitForCoolerStory() }
            let planned = max(run.plan.count, part)
            literatureNote = "Writing part \(part) of \(planned)"
            StoryWriting.shared.finished(parts: part - 1, of: planned)
            let target = EroticLiterature.wordTarget(part: part, plan: run.plan)
            let closing = part >= run.plan.count
            let offer = run.choiceParts.contains(part)
            let soFar = EroticLiterature.storyContext(EroticLiterature.join([before] + parts))
            let messages = EroticLiterature.messages(request: run.request, part: part, words: target, soFar: soFar,
                                                     closing: closing, guided: run.guided, brief: run.brief,
                                                     plan: run.plan, offerChoices: offer, picked: run.picked,
                                                     slower: run.slower)
            var parsed = try await draftedPart(messages, maxTokens: EroticLiterature.replyTokens(forWords: target),
                                               part: part, modelStore: modelStore, settings: settings)
            if EroticLiterature.splitChoices(parsed.prose).prose.isEmpty {
                parsed = try await draftedPart(messages, maxTokens: EroticLiterature.replyTokens(forWords: target),
                                               part: part, modelStore: modelStore, settings: settings)
            }
            let split = EroticLiterature.splitChoices(parsed.prose)
            if split.prose.isEmpty { throw StoryProblem.unfinished }
            if let line = parsed.title, EroticLiterature.rejectsDraft(line) { throw StoryProblem.refused }
            parts.append(split.prose)
            let body = EroticLiterature.join([before] + parts)
            if EroticLiterature.rejectsDraft(body) { throw StoryProblem.refused }
            if part == 1 { title = EroticLiterature.displayTitle(parsed.title, request: EroticLiterature.withoutGuidedTag(run.request)) }
            words = EroticLiterature.wordCount(body)
            run.nextPart += 1
            run.picked = nil
            run.slower = false
            try Task.checkCancellation()
            // A choice point: stop here with his options (only when she gave at least two).
            if offer, split.choices.count >= 2, !split.choices.contains(where: EroticLiterature.rejectsDraft) {
                run.pending = split.choices
                return (title, EroticLiterature.join(parts))
            }
        }
        run.pending = []
        let whole = EroticLiterature.join([before] + parts)
        guard EroticLiterature.keep(words: words), !EroticLiterature.rejectsDraft(whole) else {
            throw EroticLiterature.rejectsDraft(whole) ? StoryProblem.refused : StoryProblem.unfinished
        }
        return (title, EroticLiterature.join(parts))
    }

    /// Between parts of a story: while iOS reports the phone as seriously hot or worse, wait (up to
    /// `HeatPacing.maxWait`) before the next part, so a long story doesn't keep heating the phone.
    private func waitForCoolerStory() async throws {
        guard HeatPacing.shouldWait(ModelStore.currentHeat) else { return }
        let note = literatureNote
        literatureNote = "Letting the phone cool before the next part"
        defer { literatureNote = note }
        let start = Date()
        while HeatPacing.keepWaiting(ModelStore.currentHeat, waited: Date().timeIntervalSince(start)) {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(HeatPacing.checkEvery))
        }
    }

    /// One part. A draft that mentions a minor or a private name is refused and not retried as prose.
    private func draftedPart(_ messages: [PromptMessage], maxTokens: Int, part: Int, modelStore: ModelStore,
                             settings: AppSettings) async throws -> (title: String?, prose: String) {
        let raw = try await literatureComplete(messages, maxTokens: maxTokens, modelStore: modelStore, settings: settings)
        let parsed = EroticLiterature.parse(raw, part: part)
        if EroticLiterature.rejectsDraft(parsed.prose) { throw StoryProblem.refused }
        if let line = parsed.title, EroticLiterature.rejectsDraft(line) { throw StoryProblem.refused }
        return parsed
    }

    private func literatureComplete(_ messages: [PromptMessage], maxTokens: Int, modelStore: ModelStore,
                                    settings: AppSettings) async throws -> String {
        var pauses = 0
        while true {
            try await waitForChatTurn(picture: false)
            do {
                return try await literatureCompleteOnce(messages, maxTokens: maxTokens, modelStore: modelStore, settings: settings)
            } catch is PausedForChat where pauses < 8 {
                pauses += 1
            }
        }
    }

    private func literatureCompleteOnce(_ messages: [PromptMessage], maxTokens: Int, modelStore: ModelStore,
                                        settings: AppSettings) async throws -> String {
        guard !isBusy else { throw StudioBusy() }
        isGenerating = true
        studioTextRunning = true
        let flag = StopFlag()
        defer {
            studioPreempt = nil
            studioTextRunning = false
            isGenerating = false
        }
        guard await ensureLoaded(modelStore: modelStore, settings: settings) != nil else {
            throw StudioBusy(message: errorText ?? "She couldn't wake up.")
        }
        if flag.value { throw PausedForChat() }
        let llm = self.engine
        let work = Task { try await llm.complete(messages, maxTokens: maxTokens, story: true) }
        studioPreempt = { flag.value = true; work.cancel() }
        let text = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        if flag.value { throw PausedForChat() }
        try Task.checkCancellation()
        return text
    }

    struct StudioBusy: LocalizedError {
        var message = "She's busy in the chat. Try again in a moment."
        var errorDescription: String? { message }
    }

    /// Saves this photo's seed as her look for every photo after it.
    func keepLook(_ message: ChatMessage, context: ModelContext) {
        guard let seed = message.imageSeed else { return }
        Relationship.current(in: context).lookSeed = seed
        UserDefaults.standard.set(true, forKey: Self.lookKeptKey)
        try? context.save()
    }

    /// Back to a new random seed for each photo (Settings > Photos > Forget kept look, the chat's long-press menu).
    static func forgetLook(context: ModelContext) {
        Relationship.current(in: context).lookSeed = nil
        UserDefaults.standard.set(false, forKey: lookKeptKey)
        try? context.save()
    }

    /// Clears the "less of this" words learned from photos he redrew or deleted. The photos themselves stay.
    static func forgetRejected(context: ModelContext) {
        try? context.delete(model: RejectedPhoto.self)
        try? context.save()
    }

    /// Redraw: the same photo request with a new seed, in place (the chat's long-press menu).
    func newLook(_ message: ChatMessage, context: ModelContext, modelStore: ModelStore) {
        if !message.hearted { Self.recordRejected(message, context: context) }
        render(message, seed: UInt32.random(in: 1...UInt32.max), context: context, modelStore: modelStore)
    }

    // MARK: Her look from a photo

    static func lookRefURL(_ ref: LookRef) -> URL {
        Storage.imagesDirectory.appending(path: ref.fileName)
    }

    /// The 512 x 512 start image for one reference. A close-up is cropped to a square around the
    /// upper middle (where a face usually is); waist-up and full-body photos are fitted whole onto a
    /// blurred copy of themselves, so her body isn't cropped away.
    static func startImage(for ref: LookRef, framing: ImagePrompt.Framing, side pixels: Int = LookReference.side) -> CGImage? {
        guard let image = UIImage(contentsOfFile: lookRefURL(ref).path)?.cgImage else { return nil }
        let side = CGFloat(pixels)
        let size = CGSize(width: side, height: side)
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let fill = max(side / w, side / h)
        let fillRect = CGRect(x: (side - w * fill) / 2, y: framing == .closeUp ? min(0, (side - h * fill) / 3) : (side - h * fill) / 2,
                              width: w * fill, height: h * fill)
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let ui = UIImage(cgImage: image)
            if framing == .closeUp {
                ui.draw(in: fillRect)
                return
            }
            if let blurred = blurred(image) {
                UIImage(cgImage: blurred).draw(in: fillRect)
            } else {
                UIColor(white: 0.5, alpha: 1).setFill()
                UIRectFill(CGRect(origin: .zero, size: size))
            }
            let fit = min(side / w, side / h)
            ui.draw(in: CGRect(x: (side - w * fit) / 2, y: (side - h * fit) / 2, width: w * fit, height: h * fit))
        }
        return rendered.cgImage
    }

    private static func blurred(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(24.0, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return CIRender.context.createCGImage(output, from: input.extent)
    }

    /// Adds one reference photo, inside the app only: scaled to at most 1024 px, re-encoded (dropping
    /// location and other metadata), complete file protection. Never saved to Photos. Returns its file name.
    @discardableResult
    func addLookReference(_ data: Data, framing: ImagePrompt.Framing? = nil, context: ModelContext) throws -> String {
        let relationship = Relationship.current(in: context)
        guard relationship.lookRefs.count < LookReference.maxReferences else { throw LookError.full }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1024,
              ] as CFDictionary),
              let normalized = VisionImage.normalize(scaled, maxSide: 1024),
              let jpeg = UIImage(cgImage: normalized).jpegData(compressionQuality: 0.92)
        else { throw VisionEngine.VisionError.unreadablePhoto }
        let name = "her-look-\(UUID().uuidString).jpg"
        let url = Storage.imagesDirectory.appending(path: name)
        try jpeg.write(to: url, options: [.atomic, .completeFileProtection])
        Storage.protect(url)
        relationship.lookRefs.append(LookRef(fileName: name, framing: framing))
        relationship.lookReferenceOffered = true
        try? context.save()
        return name
    }

    enum LookError: LocalizedError {
        case full
        var errorDescription: String? { "She already has \(LookReference.maxReferences) photos for her look. Remove one first." }
    }

    func removeLookReference(_ fileName: String, context: ModelContext) {
        let relationship = Relationship.current(in: context)
        try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: fileName))
        relationship.lookRefs.removeAll { $0.fileName == fileName }
        try? context.save()
    }

    enum LookResult: Equatable {
        /// `look` is nil when the appearance wasn't (re)written.
        case done(look: String?, tagged: Int)
        /// One or more photos indicated a minor and were removed.
        case refused(removed: Int)
        case failed(String)
    }

    /// With the vision model on the phone, in one model load: tags each untagged photo by framing
    /// (never overriding a hand tag), then writes her look from all the photos together (he can edit it).
    /// The adult-only check applies to every answer: a photo that indicates a minor is deleted, and if
    /// the combined answer indicates one, every reference is deleted and nothing is written.
    func analyzeLook(context: ModelContext, modelStore: ModelStore, writeAppearance: Bool = true) async -> LookResult {
        let relationship = Relationship.current(in: context)
        let refs = relationship.lookRefs
        guard !refs.isEmpty else { return .failed("No photos for her look yet.") }
        guard let urls = modelStore.visionURLs else { return .failed("The vision model is not on this phone.") }
        guard !isBusy else { return .failed("She's busy. Try again in a moment.") }
        isGenerating = true
        isLooking = true
        defer {
            isLooking = false
            isGenerating = false
        }
        // Never more than one model in memory, and never unloaded under memory upkeep.
        await upkeepTask?.value
        await engine.unload()
        await images.unload()

        let toTag = refs.filter { $0.framing == nil }
        var jobs = toTag.map { VisionEngine.Job(photos: [Self.lookRefURL($0)], instruction: VisionPrompt.framingInstruction) }
        if writeAppearance {
            jobs.append(VisionEngine.Job(photos: refs.map(Self.lookRefURL), instruction: VisionPrompt.combinedAppearanceInstruction(count: refs.count)))
        }
        let answers: [Result<String, Error>]
        do {
            answers = try await vision.run(jobs, model: urls.model, projector: urls.projector)
        } catch {
            return .failed("She couldn't look at the photos: \(error.localizedDescription)")
        }

        var removed: [String] = []
        var tags: [String: ImagePrompt.Framing] = [:]
        var firstError: String?
        for (ref, answer) in zip(toTag, answers) {
            switch answer {
            case .success(let text):
                if case .refused = VisionPrompt.check(text) { removed.append(ref.fileName); continue }
                if let framing = VisionPrompt.framingTag(text) { tags[ref.fileName] = framing }
            case .failure(let error):
                firstError = firstError ?? error.localizedDescription
            }
        }
        var look: String?
        if writeAppearance, let combined = answers.last, answers.count == jobs.count {
            switch combined {
            case .success(let text):
                switch VisionPrompt.check(text) {
                case .ok(let written): look = written
                case .refused: removed = refs.map(\.fileName)
                }
            case .failure(let error):
                firstError = firstError ?? error.localizedDescription
            }
        }
        if !removed.isEmpty {
            for name in removed { removeLookReference(name, context: context) }
            return .refused(removed: removed.count)
        }
        var updated = relationship.lookRefs
        for i in updated.indices {
            if let tag = tags[updated[i].fileName], updated[i].framing == nil {
                updated[i].framing = tag
                updated[i].taggedByVision = true
            }
        }
        relationship.lookRefs = updated
        if let look {
            var profile = relationship.profile
            profile.appearance = look
            relationship.profile = profile
        }
        try? context.save()
        if look == nil && tags.isEmpty, let firstError {
            return .failed("She couldn't look at the photos: \(firstError)")
        }
        return .done(look: look, tagged: tags.count)
    }

    static func imageURL(_ message: ChatMessage) -> URL? {
        message.imageFileName.map { Storage.imagesDirectory.appending(path: $0) }
    }

    private func removeImageFile(_ message: ChatMessage) {
        if let url = Self.imageURL(message) { try? FileManager.default.removeItem(at: url) }
        if let url = Self.attachmentURL(message) { try? FileManager.default.removeItem(at: url) }
        // A found picture, GIF or video is not removed here: her post in the chat is only a showing of
        // it, and the file belongs to the Found gallery (`FoundLibrary.delete`).
    }

    // MARK: Memory upkeep

    /// `deferred`: a photo is about to be made; what's due is remembered and done after the next reply.
    private func scheduleUpkeep(context: ModelContext, tokens: Int, deferred: Bool = false) {
        let relationship = Relationship.current(in: context)
        let turns = relationship.completedTurns
        var doFacts = MemoryRules.shouldExtractFacts(completedTurns: turns)
        var doSummary = MemoryRules.shouldSummarize(completedTurns: turns) && relationship.summaryUpdatedAtTurn != turns
        if deferred {
            owedFacts = owedFacts || doFacts
            owedSummary = owedSummary || doSummary
            return
        }
        doFacts = doFacts || owedFacts
        doSummary = doSummary || owedSummary
        owedFacts = false
        owedSummary = false
        guard doFacts || doSummary else { return }
        upkeepTask = Task { [weak self] in
            guard let self else { return }
            if doFacts { await self.updateFacts(context: context, tokens: tokens) }
            if doSummary { await self.updateSummary(context: context, tokens: tokens) }
            self.upkeepTask = nil
        }
    }

    /// Her chat prompt exactly as she last read it (same rules, same turns, same cut), plus one
    /// instruction at the end. The engine keeps what it already read and only reads the instruction,
    /// instead of re-reading thousands of tokens for each caption, photo, fact and summary call.
    private func basePrompt(context: ModelContext, tokens: Int, instruction: String) -> [PromptMessage] {
        let relationship = Relationship.current(in: context)
        let history = Self.chatMessages(in: context)
        let turns = noted(Self.promptTurns(history), history: history, context: context)
        let used = promptCompact ? min(tokens, Self.compactContext) : tokens
        var prompt = builder(tokens: used, photos: photosInPrompt, relationship: relationship)
            .build(profile: relationship.profile, facts: memoryLines(context: context), summary: relationship.summary, turns: turns)
        prompt.append(PromptMessage(role: .user, content: "[Memory note, not part of the conversation] " + instruction))
        return prompt
    }

    /// Notes what's new, by kind and importance. An update or a contradiction replaces the old memory
    /// (never a duplicate); pinned memories are never replaced by the model.
    private func updateFacts(context: ModelContext, tokens: Int) async {
        let stored = Self.facts(in: context)
        let known = stored.map(\.item)
        let prompt = basePrompt(context: context, tokens: tokens, instruction: MemoryRanking.instruction(known: known, userName: userName))
        guard let reply = try? await engine.complete(prompt) else { return }
        applyNotes(MemoryRanking.parse(reply), stored: stored, spokenOn: Date(), reviewedAt: nil, context: context)
    }

    /// Keeps the model's notes: an update or a contradiction replaces the old memory (never a
    /// duplicate), pinned memories are never replaced, a follow-up gets the time she may ask about it.
    /// Returns how many notes were added or changed.
    @discardableResult
    private func applyNotes(_ notes: [MemoryRanking.Parsed], stored: [RememberedFact], spokenOn: Date, reviewedAt: Date?,
                            context: ModelContext) -> Int {
        let known = stored.map(\.item)
        var items = known
        var stored = stored
        var changed = 0
        for parsed in notes {
            let hinted = parsed.replaces.flatMap { known.indices.contains($0 - 1) ? known[$0 - 1].id : nil }
            let target = hinted.flatMap { id in items.first { $0.id == id && !$0.pinned }?.id }
            let askAfter = parsed.item.kind == .followUp ? DayReview.askAfter(parsed.after, spokenOn: spokenOn) : nil
            switch MemoryRanking.update(for: parsed.item, replacing: target, in: items) {
            case .replace(let id):
                guard let fact = stored.first(where: { $0.id == id }), !fact.pinned else { continue }
                fact.text = parsed.item.text
                fact.kind = parsed.item.kind
                fact.importance = parsed.item.importance
                fact.updatedAt = Date()
                if let askAfter { fact.askAfter = askAfter; fact.askedAt = nil }
                if let reviewedAt { fact.reviewedAt = reviewedAt }
                if let i = items.firstIndex(where: { $0.id == id }) { items[i] = fact.item }
                changed += 1
            case .duplicate(let id):
                stored.first { $0.id == id }?.updatedAt = Date()
            case .add:
                let fact = RememberedFact(text: parsed.item.text, kind: parsed.item.kind, importance: parsed.item.importance)
                fact.askAfter = askAfter
                fact.reviewedAt = reviewedAt
                context.insert(fact)
                stored.append(fact)
                items.append(fact.item)
                changed += 1
            }
        }
        try? context.save()
        return changed
    }

    // MARK: Overnight review (his request)

    enum DayReviewOutcome: Equatable {
        case nothingNew
        case noted(Int)
        case couldNotLoad
        case stopped
    }

    /// True while her overnight review is running.
    private(set) var isReviewingDay = false

    /// Starts her look back at the day as her own background work (the same slot as her prepared
    /// texts and call messages, so it never runs beside a reply, a photo or another job). False when
    /// something else is running. `done` gets the outcome.
    @discardableResult
    func startDayReview(context: ModelContext, modelStore: ModelStore, settings: AppSettings,
                        done: @escaping @MainActor (DayReviewOutcome) -> Void) -> Bool {
        guard backgroundTask == nil, !isBusy, !StoryWriting.isOn, !isReviewingDay,
              !ImageEngine.shared.activity.isBusy, !ComicJobs.shared.anyRunning,
              !ReadAloudCenter.shared.isPlaying, !CallCenter.shared.isActive else { return false }
        backgroundTask = Task { [weak self] in
            guard let self else { return }
            defer { self.backgroundTask = nil }
            let outcome = await Self.$inBackground.withValue(true) {
                await self.reviewDay(context: context, modelStore: modelStore, settings: settings)
            }
            done(outcome)
        }
        return true
    }

    /// Reads the day's messages again in parts and keeps what's worth remembering. Only her chat
    /// model is loaded (the photo model is let go first, by `ensureLoaded`).
    private func reviewDay(context: ModelContext, modelStore: ModelStore, settings: AppSettings) async -> DayReviewOutcome {
        isReviewingDay = true
        defer { isReviewingDay = false }
        let started = Date()
        tidyFollowUps(context: context, now: started)
        // What goes to her AI keeps the one line that stays (`ChildrenGuard.blocksText`).
        let lines = Self.chatMessages(in: context)
            .filter { !$0.text.isEmpty && !ChildrenGuard.blocksText($0.text) }
            .map { DayReview.Line(fromHim: $0.role == .user, text: ImagePrompt.extractMarker($0.text).text, date: $0.createdAt) }
        let fresh = DayReview.toReview(lines, reviewedThrough: DayReviewStore.reviewedThrough, now: started)
        guard DayReview.worthReviewing(fresh), let through = fresh.last?.date else {
            EngineLog.add("overnight review: nothing new to look back on")
            return .nothingNew
        }
        guard let tokens = await ensureLoaded(modelStore: modelStore, settings: settings), !Task.isCancelled else {
            return Task.isCancelled ? .stopped : .couldNotLoad
        }
        let relationship = Relationship.current(in: context)
        let parts = DayReview.parts(fresh, userName: userName)
        EngineLog.add("overnight review: reading \(fresh.count) messages in \(parts.count) part(s)")
        var noted = 0
        for (index, part) in parts.enumerated() {
            if Task.isCancelled { break }
            // Follow-ups she has already asked about aren't shown (the numbers match `applyNotes`).
            let stored = Self.facts(in: context).filter { $0.kind.inMemoryBlock || $0.askedAt == nil }
            let known = stored.map(\.item)
            var prompt = builder(tokens: tokens, photos: false, relationship: relationship)
                .build(profile: relationship.profile, facts: memoryLines(context: context), summary: relationship.summary, turns: [])
            let instruction = DayReview.instruction(part: part.text, index: index, of: parts.count, known: known, userName: userName)
            prompt.append(PromptMessage(role: .user, content: "[Memory note, not part of the conversation] " + instruction))
            guard let reply = try? await engine.complete(prompt, maxTokens: 360), !Task.isCancelled else { break }
            noted += applyNotes(MemoryRanking.parse(reply), stored: stored, spokenOn: part.spokenOn, reviewedAt: started, context: context)
            DayReviewStore.reviewedThrough = min(through, part.spokenOn)
        }
        if Task.isCancelled { return .stopped }
        DayReviewStore.reviewedThrough = through
        EngineLog.add("overnight review: \(noted) note(s) kept")
        return noted == 0 ? .nothingNew : .noted(noted)
    }

    /// Follow-ups she asked about a while ago, or never got to in time, are let go.
    private func tidyFollowUps(context: ModelContext, now: Date) {
        let facts = Self.facts(in: context)
        let gone = Set(DayReview.expired(facts.compactMap(\.followUp), now: now))
        guard !gone.isEmpty else { return }
        for fact in facts where gone.contains(fact.id) { context.delete(fact) }
        try? context.save()
    }

    /// The one due follow-up for her note ("ask how it went"), marked as asked. No family follow-up
    /// while the chat is intimate.
    fileprivate func followUpLine(context: ModelContext, now: Date, intimate: Bool) -> String? {
        let facts = Self.facts(in: context).filter {
            !ChildrenGuard.blocksText($0.text) && !(intimate && ChildrenGuard.mentionsFamilyInText($0.text))
        }
        guard let due = DayReview.dueFollowUp(facts.compactMap(\.followUp), now: now),
              let fact = facts.first(where: { $0.id == due.id }) else { return nil }
        fact.askedAt = now
        try? context.save()
        return DayReview.followUpLine(due)
    }

    private func updateSummary(context: ModelContext, tokens: Int) async {
        let relationship = Relationship.current(in: context)
        let prompt = basePrompt(context: context, tokens: tokens, instruction: MemoryRules.summaryInstruction(previous: relationship.summary, userName: userName))
        guard let reply = try? await engine.complete(prompt), !reply.isEmpty else { return }
        relationship.summary = reply
        relationship.summaryUpdatedAt = Date()
        relationship.summaryUpdatedAtTurn = relationship.completedTurns
        try? context.save()
    }

    // MARK: Setup interview

    func startSetupIfNeeded(context: ModelContext) {
        let relationship = Relationship.current(in: context)
        guard !relationship.setupComplete else { return }
        if Self.setupMessages(in: context).isEmpty, let step = SetupInterview.nextStep(after: 0) {
            context.insert(ChatMessage(role: .assistant, text: step.question, isSetup: true))
            try? context.save()
        }
    }

    func answerSetup(_ text: String, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let relationship = Relationship.current(in: context)
        guard let step = SetupInterview.nextStep(after: relationship.setupAnswered) else { return }
        context.insert(ChatMessage(role: .user, text: clean, isSetup: true, createdAt: Date()))
        var profile = relationship.profile
        profile[step.field] = clean
        relationship.profile = profile
        relationship.setupAnswered += 1
        if let next = SetupInterview.nextStep(after: relationship.setupAnswered) {
            context.insert(ChatMessage(role: .assistant, text: next.question, isSetup: true, createdAt: Date().addingTimeInterval(0.01)))
        } else {
            // Her closing line stays on the setup screen until he taps Start talking (`finishSetup`), so he reads it.
            context.insert(ChatMessage(role: .assistant, text: SetupInterview.closing, isSetup: true, createdAt: Date().addingTimeInterval(0.01)))
        }
        try? context.save()
    }

    /// Skip for now, on a question marked optional: its field stays empty and she asks the next one.
    func skipSetup(context: ModelContext) {
        let relationship = Relationship.current(in: context)
        guard let step = SetupInterview.nextStep(after: relationship.setupAnswered), step.optional else { return }
        relationship.setupAnswered += 1
        if let next = SetupInterview.nextStep(after: relationship.setupAnswered) {
            context.insert(ChatMessage(role: .assistant, text: next.question, isSetup: true))
        } else {
            context.insert(ChatMessage(role: .assistant, text: SetupInterview.closing, isSetup: true))
        }
        try? context.save()
    }

    /// Start talking: setup ends and her closing line opens the chat as her first message (plain text, no
    /// model), so the first conversation never starts on an empty screen.
    func finishSetup(context: ModelContext) {
        let relationship = Relationship.current(in: context)
        guard !relationship.setupComplete, SetupInterview.nextStep(after: relationship.setupAnswered) == nil else { return }
        if Self.chatMessages(in: context).isEmpty {
            context.insert(ChatMessage(role: .assistant, text: SetupInterview.closing))
        }
        relationship.setupComplete = true
        try? context.save()
    }

    // MARK: Clearing

    func clearEverything(context: ModelContext) {
        stop()
        try? FileManager.default.removeItem(at: Storage.imagesDirectory)
        try? context.delete(model: ChatMessage.self)
        try? context.delete(model: FoundItem.self)
        try? context.delete(model: RememberedFact.self)
        try? context.delete(model: PendingMessage.self)
        try? context.delete(model: RejectedPhoto.self)
        turnNoteCache = nil
        try? context.delete(model: CaptionedPhoto.self)
        try? context.delete(model: Comic.self)
        try? context.delete(model: Room.self)
        UserDefaults.standard.set(false, forKey: "roomsSeeded")
        selectedRoomID = nil
        let relationship = Relationship.current(in: context)
        relationship.summary = ""
        relationship.lookRefs = []
        relationship.summaryUpdatedAt = nil
        relationship.summaryUpdatedAtTurn = 0
        relationship.completedTurns = 0
        try? context.save()
    }

    // MARK: Queries

    static func chatMessages(in context: ModelContext) -> [ChatMessage] {
        let descriptor = FetchDescriptor<ChatMessage>(
            predicate: #Predicate { $0.isSetup == false },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    static func setupMessages(in context: ModelContext) -> [ChatMessage] {
        let descriptor = FetchDescriptor<ChatMessage>(
            predicate: #Predicate { $0.isSetup == true },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    static func facts(in context: ModelContext) -> [RememberedFact] {
        (try? context.fetch(FetchDescriptor<RememberedFact>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }
}

/// The streaming reply's text, observed only by the bubble that shows it.
@MainActor
@Observable
final class LiveReply {
    var text = ""
}

/// Collects tokens off the main thread and hands them over in batches (see StreamThrottle).
actor TokenBatcher {
    private var throttle = StreamThrottle()
    private let start = ContinuousClock.now

    func add(_ token: String) -> String? {
        let elapsed = ContinuousClock.now - start
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return throttle.add(token, at: seconds)
    }

    func flush() -> String { throttle.flush() }
}

// MARK: Rooms

extension ChatController {
    static func rooms(in context: ModelContext) -> [Room] {
        let descriptor = FetchDescriptor<Room>(sortBy: [SortDescriptor(\.order), SortDescriptor(\.createdAt)])
        return (try? context.fetch(descriptor)) ?? []
    }

    static func room(id: UUID, context: ModelContext) -> Room? {
        rooms(in: context).first { $0.id == id }
    }

    /// The picked room, else the one his request (or her description) names.
    static func room(for request: String?, scene: String, picked: UUID?, context: ModelContext) -> Room? {
        let all = rooms(in: context)
        if let picked, let room = all.first(where: { $0.id == picked }) { return room }
        let names = all.map(\.name)
        if let request, let i = Rooms.named(in: request, names: names) { return all[i] }
        if let i = Rooms.named(in: scene, names: names) { return all[i] }
        return nil
    }

    /// Bedroom, Kitchen and Living Room, once, with no photos.
    static func seedRoomsIfNeeded(context: ModelContext) {
        guard !UserDefaults.standard.bool(forKey: "roomsSeeded") else { return }
        if rooms(in: context).isEmpty {
            for (i, name) in Rooms.defaultNames.enumerated() { context.insert(Room(name: name, order: i)) }
            try? context.save()
        }
        UserDefaults.standard.set(true, forKey: "roomsSeeded")
    }

    @discardableResult
    func addRoom(named raw: String, context: ModelContext) -> Room? {
        guard let name = Rooms.cleanName(raw) else { return nil }
        let order = (Self.rooms(in: context).map(\.order).max() ?? -1) + 1
        let room = Room(name: name, order: order)
        context.insert(room)
        try? context.save()
        return room
    }

    func renameRoom(_ room: Room, to raw: String, context: ModelContext) {
        guard let name = Rooms.cleanName(raw) else { return }
        room.name = name
        try? context.save()
    }

    func setRoomMood(_ room: Room, to raw: String, context: ModelContext) {
        let mood = Rooms.cleanMood(raw)
        guard room.mood != mood else { return }
        room.mood = mood
        try? context.save()
    }

    func deleteRoom(_ room: Room, context: ModelContext) {
        for name in room.photos { try? FileManager.default.removeItem(at: Self.roomPhotoURL(name)) }
        if selectedRoomID == room.id { selectedRoomID = nil }
        context.delete(room)
        try? context.save()
    }

    static func roomPhotoURL(_ name: String) -> URL {
        Storage.imagesDirectory.appending(path: name)
    }

    /// Adds a room photo inside the app only: at most 1024 px, re-encoded (no location or other
    /// metadata), complete file protection. Never saved to Photos.
    func addRoomPhoto(_ data: Data, to room: Room, context: ModelContext) throws {
        guard room.photos.count < Rooms.maxPhotos else { throw RoomError.full }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1024,
              ] as CFDictionary),
              let normalized = VisionImage.normalize(scaled, maxSide: 1024),
              let jpeg = UIImage(cgImage: normalized).jpegData(compressionQuality: 0.92)
        else { throw VisionEngine.VisionError.unreadablePhoto }
        let name = "room-\(UUID().uuidString).jpg"
        let url = Self.roomPhotoURL(name)
        try jpeg.write(to: url, options: [.atomic, .completeFileProtection])
        Storage.protect(url)
        room.photos.append(name)
        try? context.save()
    }

    func removeRoomPhoto(_ name: String, from room: Room, context: ModelContext) {
        try? FileManager.default.removeItem(at: Self.roomPhotoURL(name))
        room.photos.removeAll { $0 == name }
        try? context.save()
    }

    enum RoomError: LocalizedError {
        case full
        var errorDescription: String? { "A room can have \(Rooms.maxPhotos) photos. Remove one first." }
    }

    /// With the vision model on the phone: removes room photos that show any person, so no one is ever
    /// carried into a generated picture. Returns how many were removed, or nil if it couldn't check.
    func checkRoomPhotos(_ names: [String], in room: Room, context: ModelContext, modelStore: ModelStore) async -> Int? {
        guard !names.isEmpty, let urls = modelStore.visionURLs, !isBusy else { return nil }
        isGenerating = true
        isLooking = true
        defer {
            isLooking = false
            isGenerating = false
        }
        await upkeepTask?.value
        await engine.unload()
        await images.unload()
        let jobs = names.map { VisionEngine.Job(photos: [Self.roomPhotoURL($0)], instruction: Rooms.peopleInstruction) }
        guard let answers = try? await vision.run(jobs, model: urls.model, projector: urls.projector) else { return nil }
        var removed = 0
        for (name, answer) in zip(names, answers) {
            // Unclear answers are treated as "someone is there": the photo isn't kept.
            let count = (try? answer.get()).flatMap(Rooms.peopleCount) ?? 1
            if count > 0 {
                removeRoomPhoto(name, from: room, context: context)
                removed += 1
            }
        }
        return removed
    }

    /// The starting image from a room photo: filled and center-cropped to the model's square size, so
    /// the room keeps its proportions.
    static func roomStartImage(_ name: String, side pixels: Int) -> CGImage? {
        roomStartImage(name, width: pixels, height: pixels)
    }

    /// The photo filled and center-cropped to `width` x `height` (the shape being drawn).
    static func roomStartImage(_ name: String, width: Int, height: Int) -> CGImage? {
        guard let image = UIImage(contentsOfFile: roomPhotoURL(name).path) else { return nil }
        let tw = CGFloat(width), th = CGFloat(height)
        let w = image.size.width, h = image.size.height
        guard w > 0, h > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let fill = max(tw / w, th / h)
        let rect = CGRect(x: (tw - w * fill) / 2, y: (th - h * fill) / 2, width: w * fill, height: h * fill)
        return UIGraphicsImageRenderer(size: CGSize(width: tw, height: th), format: format).image { _ in
            image.draw(in: rect)
        }.cgImage
    }
}

// MARK: Studio: his own photos

extension ChatController {
    /// One of his photos for the captions library, inside the app only: at most 2048 px, re-encoded
    /// (no location or other metadata), complete file protection. Never saved to Photos.
    nonisolated static func importStudioPhoto(_ data: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2048,
              ] as CFDictionary),
              let normalized = VisionImage.normalize(scaled, maxSide: 2048),
              let jpeg = UIImage(cgImage: normalized).jpegData(compressionQuality: 0.92)
        else { throw VisionEngine.VisionError.unreadablePhoto }
        let name = "studio-import-\(UUID().uuidString).jpg"
        let url = Storage.imagesDirectory.appending(path: name)
        try jpeg.write(to: url, options: [.atomic, .completeFileProtection])
        Storage.protect(url)
        return name
    }

    /// The vision model reads one of his photos (with the adult check), for her caption. Uses the
    /// chat's busy state, and the chat and image models leave memory first.
    func studioSee(_ fileName: String, modelStore: ModelStore) async throws -> String {
        guard let urls = modelStore.visionURLs else {
            throw StudioBusy(message: "Download \"Seeing your photos\" in her Info page > Her mind so she can see it.")
        }
        guard !isBusy else { throw StudioBusy() }
        isGenerating = true
        isLooking = true
        defer {
            isLooking = false
            isGenerating = false
        }
        await upkeepTask?.value
        await engine.unload()
        await images.unload()
        let text = try await vision.describe(photo: Storage.imagesDirectory.appending(path: fileName),
                                             model: urls.model, projector: urls.projector)
        switch VisionPrompt.check(text) {
        case .ok(let seen): return seen
        case .refused: throw PictureError.refused
        }
    }

    /// The comic judge (`ComicJudge`): the vision model looks at a finished panel, and at the panel
    /// before it for repeats, and answers the judge's fixed lines. Nil when the vision model isn't on
    /// the phone, the chat stays busy, or the look fails (the picture is then kept as drawn). The chat
    /// and image models leave memory first, so only one model is ever loaded.
    func studioJudge(_ fileName: String, previous: String?, modelStore: ModelStore) async -> String? {
        guard let urls = modelStore.visionURLs else { return nil }
        var waited = 0
        while isBusy {
            if Task.isCancelled || waited > 60 { return nil }
            waited += 1
            try? await Task.sleep(for: .seconds(1))
        }
        isGenerating = true
        isLooking = true
        defer {
            isLooking = false
            isGenerating = false
        }
        await upkeepTask?.value
        await engine.unload()
        await images.unload()
        let photo = Storage.imagesDirectory.appending(path: fileName)
        let before = previous.map { Storage.imagesDirectory.appending(path: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let job = VisionEngine.Job(photos: (before.map { [$0] } ?? []) + [photo],
                                   instruction: ComicJudge.instruction(hasPrevious: before != nil))
        notePicture(.checking)
        defer { if picturePhase == .checking { picturePhase = nil } }
        return await Self.judgeWithLimit(job, urls: urls)
    }
}

// MARK: - Memory, voice, hearts

extension ChatController {
    /// The prompt builder with his core sheet and voice lines for her.
    fileprivate func builder(tokens: Int, photos: Bool, relationship: Relationship) -> PromptBuilder {
        var builder = PromptBuilder(userName: userName, contextTokens: tokens, photosEnabled: photos)
        builder.coreSheet = relationship.coreSheet
        builder.voiceExamples = relationship.voiceExamples
        builder.turnTokenCap = ContextTrim.turnTokensWithSummary
        builder.phoneActionsEnabled = WorldContextCenter.shared.actionsReady
        return builder
    }

    /// Her hearted replies and photos as training conversations (`LovedExport`), one JSON line each,
    /// with the system prompt she reads today (his sheet, rules and what she remembers). Built only
    /// when he taps Export on Replies you loved.
    func lovedTrainingFile(context: ModelContext) -> (text: String, count: Int) {
        let history = Self.chatMessages(in: context)
        // Each message in the same form the chat model saw it (her photo as its hidden [photo: …] line).
        let turns: [LovedExport.Turn] = history.filter { $0.foundKindRaw == nil }.compactMap { message in
            Self.promptTurns([message]).first.map {
                LovedExport.Turn(id: message.id, role: $0.role, content: $0.content, createdAt: message.createdAt, hearted: message.hearted)
            }
        }
        let pairs = LovedExport.pairs(from: turns)
        let relationship = Relationship.current(in: context)
        let facts = memoryLines(context: context)
        let text = LovedExport.jsonl(pairs) { pair in
            builder(tokens: 100_000, photos: pair.hasPhoto, relationship: relationship)
                .build(profile: relationship.profile, facts: facts, summary: "", turns: pair.turns)
                .first?.content ?? ""
        }
        return (text, pairs.count)
    }

    /// Pinned memories always, then the most important and recent ones that fit.
    fileprivate func memoryLines(context: ModelContext) -> [String] {
        MemoryRanking.lines(MemoryRanking.select(Self.facts(in: context).filter(\.kind.inMemoryBlock).map(\.item), budgetTokens: Self.memoryBudget))
    }

    /// Adds the hidden note (time, plans, recalled moments, hearted replies) to his newest message.
    fileprivate func noted(_ turns: [PromptMessage], history: [ChatMessage], context: ModelContext) -> [PromptMessage] {
        guard let last = history.last, last.role == .user, var final = turns.last, final.role == .user else { return turns }
        let note: String
        if let cache = turnNoteCache, cache.id == last.id {
            note = cache.note
        } else {
            note = makeNote(for: last, history: history, context: context)
            turnNoteCache = (last.id, note)
        }
        // Talk mode's line is added fresh each time (not cached), so a change in the + panel counts at once.
        // It goes inside the notes, before the "[His message]" marker that ends them.
        var withTalk = note
        if let talk = TalkModeCenter.shared.noteLine {
            let marker = "[His message]\n"
            if withTalk.hasSuffix(marker) {
                withTalk = String(withTalk.dropLast(marker.count)) + talk + "\n" + marker
            } else {
                withTalk = talk + "\n" + withTalk
            }
        }
        final.content = withTalk + final.content
        return Array(turns.dropLast()) + [final]
    }

    private func makeNote(for message: ChatMessage, history: [ChatMessage], context: ModelContext) -> String {
        let previousFromHim = history.dropLast().last { $0.role == .user && !$0.isSetup }?.createdAt
        let time = TurnNote.timeLine(now: message.createdAt, lastFromHim: previousFromHim)
        let plans = Self.facts(in: context).filter { $0.kind == .plan }.sorted { $0.updatedAt > $1.updatedAt }.prefix(3).map(\.text)
        var recalled: [String] = []
        var loved: [String] = []
        if message.embeddingData == nil { Self.embed(message) }
        if let data = message.embeddingData {
            let query = Retrieval.decode(data)
            // Older than what the prompt already holds.
            let older = history.dropLast(40).filter { !$0.isSetup && $0.embeddingData != nil && !$0.text.isEmpty }
            let byID = Dictionary(uniqueKeysWithValues: older.map { ($0.id, $0) })
            let found = Retrieval.top(ContextTrim.recalledMoments, for: query, in: older.map { .init(id: $0.id, vector: Retrieval.decode($0.embeddingData!)) }, threshold: 0.55)
            let day = DateFormatter()
            day.dateFormat = "MMM d"
            recalled = found.compactMap { id, _ in
                byID[id].map { m in "On \(day.string(from: m.createdAt)) \(m.role == .user ? "he said" : "you said"): \(m.text.prefix(220))" }
            }
            let hearts = history.filter { $0.role == .assistant && $0.hearted && $0.imageScene == nil && $0.embeddingData != nil && !$0.text.isEmpty }
            let heartByID = Dictionary(uniqueKeysWithValues: hearts.map { ($0.id, $0) })
            loved = Retrieval.top(ContextTrim.lovedReplies, for: query, in: hearts.map { .init(id: $0.id, vector: Retrieval.decode($0.embeddingData!)) }, threshold: 0.3)
                .compactMap { heartByID[$0.0].map { String($0.text.prefix(220)) } }
        }
        // Her mood, carried across days, and dated memories that are due or bear on what he said.
        let relationship = Relationship.current(in: context)
        let moodLine = Mood.noteLine(relationship.mood, now: message.createdAt)
        // While the chat is intimate, no family date is raised.
        let intimate = ChildrenGuard.intimateContext(recentTurns: history.filter { !$0.isSetup }.map(\.text))
        let dated = Self.datedMemories(in: context).filter { !(intimate && ChildrenGuard.mentionsFamilyInText($0.text)) }
        let (datedLines, raised) = DatedMemories.noteLines(dated.map(\.item), message: message.text, now: message.createdAt)
        Self.markRaised(raised, in: dated, at: message.createdAt, context: context)
        // Something he mentioned that has happened now: she asks how it went (once).
        let followUp = followUpLine(context: context, now: message.createdAt, intimate: intimate)
        let photoLine = Self.lastPhotoLine(history: history, message: message).map { "\n" + $0 } ?? ""
        // The room he picked at the top of the chat: she knows where they are, and its mood.
        let picked = selectedRoomID.flatMap { Self.room(id: $0, context: context) }
        let roomLine = Rooms.noteLine(name: picked?.name, mood: picked?.mood ?? "").map { "\n" + $0 } ?? ""
        // What she notices (Focus, place, weather, calendar, reminders, health, music, battery), each behind its own switch.
        let world = WorldContextCenter.shared.noteLines(now: message.createdAt, intimate: intimate)
        var worldLine = world.isEmpty ? "" : "\n" + world.joined(separator: "\n")
        if WorldContextCenter.shared.actionsReady { worldLine += "\n" + PhoneAction.todayLine(now: message.createdAt) }
        // His mood emoji: a message that is only one emoji from his set tells her the mood he means.
        let emojiLine = MoodEmoji.noteLine(for: message.text, in: MoodEmojiStore.entries).map { "\n" + $0 } ?? ""
        return TurnNote.build(time: time + "\n" + moodLine + roomLine + photoLine + worldLine + emojiLine, plans: [followUp].compactMap { $0 } + datedLines + Array(plans), recalled: recalled, loved: loved)
    }

    // MARK: Embeddings (on device)

    private static let embedder = NLEmbedding.sentenceEmbedding(for: .english)

    /// Stores the message's sentence embedding (Apple's on-device model). Skipped when unavailable.
    static func embed(_ message: ChatMessage) {
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let embedder, let vector = embedder.vector(for: String(text.prefix(1000))) else { return }
        message.embeddingData = Retrieval.encode(vector.map(Float.init))
    }

    /// Embeds older messages a few at a time while the app is idle, so all of the chat can be recalled.
    /// Runs on the main thread, so it embeds a few at a time and lets the chat scroll in between
    /// (60 in one go froze the chat for a second or more). Photos and shared items have no text and
    /// are skipped by the fetch itself, so they no longer fill every batch.
    func backfillEmbeddings(context: ModelContext, limit: Int = 24) async {
        var descriptor = FetchDescriptor<ChatMessage>(predicate: #Predicate { $0.embeddingData == nil && !$0.isSetup && $0.text != "" })
        descriptor.fetchLimit = limit
        guard let missing = try? context.fetch(descriptor), !missing.isEmpty else { return }
        for (index, message) in missing.enumerated() {
            if isBusy || Task.isCancelled { break }
            Self.embed(message)
            if index % 4 == 3 { try? await Task.sleep(for: .milliseconds(120)) }
        }
        try? context.save()
    }

    // MARK: Hearts

    func toggleHeart(_ message: ChatMessage, context: ModelContext) {
        message.hearted.toggle()
        // A light tap, like a Messages tapback, so a double-tap heart is felt.
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if message.hearted, message.embeddingData == nil { Self.embed(message) }
        try? context.save()
    }

    /// Another photo like this one: same scene and request, a nearby new seed.
    func moreLikeThis(_ message: ChatMessage, context: ModelContext, modelStore: ModelStore) {
        guard !isBusy, let scene = message.imageScene else { return }
        let copy = ChatMessage(role: .assistant, text: "")
        copy.imageScene = scene
        copy.imageRequest = message.imageRequest
        copy.imageRoomID = message.imageRoomID
        context.insert(copy)
        try? context.save()
        render(copy, seed: UInt32.random(in: 1...UInt32.max), context: context, modelStore: modelStore)
    }

    /// Hearted photos from the chat and from the captions library. Library images without a recipe
    /// (his uploads, pasted or saved from a link) count through their on-device style tags; those
    /// have no seed of their own (seed 0).
    static func heartedRecipes(in context: ModelContext, includePanels: Bool = true) -> [PhotoRecipe] {
        let descriptor = FetchDescriptor<ChatMessage>(predicate: #Predicate { $0.hearted && $0.recipeData != nil })
        var recipes = ((try? context.fetch(descriptor)) ?? []).compactMap { $0.recipeData.flatMap { try? JSONDecoder().decode(PhotoRecipe.self, from: $0) } }
        let library = (try? context.fetch(FetchDescriptor<CaptionedPhoto>(predicate: #Predicate { $0.hearted }))) ?? []
        for photo in library {
            if let data = photo.recipeData, let recipe = try? JSONDecoder().decode(PhotoRecipe.self, from: data) {
                recipes.append(recipe)
            } else if let tags = photo.styleTags, !tags.isEmpty {
                recipes.append(StyleTags.recipe(tags: tags, seed: 0))
            }
        }
        // Hearted comic panels (his request): their scene words, names of the cast left out.
        if includePanels {
            for comic in (try? context.fetch(FetchDescriptor<Comic>())) ?? [] {
                for panel in comic.pages.flatMap(\.panels) where panel.isHearted {
                    if let recipe = Comics.heartRecipe(panel, others: comic.others) { recipes.append(recipe) }
                }
            }
        }
        return recipes
    }

    /// The recipe of the last picture made (for the captions library).
    var lastPhotoRecipeData: Data? { lastRecipe.flatMap { try? JSONEncoder().encode($0) } }

    /// Heart or unheart a captions-library image. An image without a recipe gets its neutral style
    /// tags read once by the vision model on the phone (when it's installed and nothing else runs).
    func toggleHeart(_ photo: CaptionedPhoto, context: ModelContext, modelStore: ModelStore) {
        photo.hearted.toggle()
        try? context.save()
        guard photo.hearted, photo.recipeData == nil, photo.styleTags == nil,
              let file = photo.plainFileName ?? photo.fileName, let urls = modelStore.visionURLs, !isBusy else { return }
        Task {
            isGenerating = true
            isLooking = true
            defer {
                isLooking = false
                isGenerating = false
            }
            await yieldToHim()
            await upkeepTask?.value
            await engine.unload()
            await images.unload()
            // A GIF is read from its first frame.
            var target = Storage.imagesDirectory.appending(path: file)
            var temporary: URL?
            if photo.isAnimated, let data = try? Data(contentsOf: target), let first = GIFTools.frames(data)?.images.first,
               let png = UIImage(cgImage: first).pngData() {
                let url = Storage.imagesDirectory.appending(path: "tags-\(UUID().uuidString).png")
                try? png.write(to: url, options: [.atomic, .completeFileProtection])
                temporary = url
                target = url
            }
            defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
            guard let answer = try? await vision.describe(photo: target, model: urls.model, projector: urls.projector,
                                                         instruction: StyleTags.instruction) else { return }
            if let tags = StyleTags.parse(answer) {
                photo.styleTags = tags
            } else {
                // Refused by the age check or unreadable: it never counts as a preference.
                photo.hearted = false
            }
            try? context.save()
        }
    }

    static func rejectedPrompts(in context: ModelContext) -> [String] {
        var descriptor = FetchDescriptor<RejectedPhoto>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        descriptor.fetchLimit = 40
        return ((try? context.fetch(descriptor)) ?? []).map(\.prompt)
    }

    /// A photo he deleted or had redone counts as a soft "less of this".
    static func recordRejected(_ message: ChatMessage, context: ModelContext) {
        guard let data = message.recipeData, let recipe = try? JSONDecoder().decode(PhotoRecipe.self, from: data) else { return }
        context.insert(RejectedPhoto(prompt: recipe.prompt))
    }
}

// MARK: - She writes first

extension ChatController {
    /// True inside her background work (texts and photos she prepares on her own).
    @TaskLocal static var inBackground = false

    /// Anything he starts stops her background work and waits for it to let go of the models, so
    /// two models are never loaded at once.
    func yieldToHim() async {
        guard !Self.inBackground, let task = backgroundTask else { return }
        stopBackgroundWork()
        await task.value
    }

    /// Stops whatever she's preparing in the background (he's here now).
    func stopBackgroundWork() {
        lastActivity = Date()
        backgroundTask?.cancel()
    }

    /// Plans today and tomorrow again (after a settings change): unwritten plans are replaced.
    func replanInitiative(context: ModelContext) {
        let pending = (try? context.fetch(FetchDescriptor<PendingMessage>())) ?? []
        let stale = pending.filter { $0.deliverAt > Date() }
        for item in stale {
            if let name = item.imageFileName { try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name)) }
            context.delete(item)
        }
        UserDefaults.standard.removeObject(forKey: "initiativePlannedDays")
        try? context.save()
        planInitiative(context: context)
    }

    private func planInitiative(context: ModelContext) {
        let settings = InitiativeStore.settings
        guard settings.enabled else { return }
        var planned = Set(UserDefaults.standard.stringArray(forKey: "initiativePlannedDays") ?? [])
        let key = DateFormatter()
        key.dateFormat = "yyyy-MM-dd"
        let pending = (try? context.fetch(FetchDescriptor<PendingMessage>())) ?? []
        let lastFromHim = Self.chatMessages(in: context).last { $0.role == .user }?.createdAt
        let count = Self.chatMessages(in: context).count
        var generator = SystemRandomNumberGenerator()
        let now = Date()
        for offset in 0...1 {
            guard let day = Calendar.current.date(byAdding: .day, value: offset, to: now) else { continue }
            let name = key.string(from: day)
            guard !planned.contains(name) else { continue }
            let slots = InitiativePlanner.plan(day: day, now: now, settings: settings, taken: pending.map(\.deliverAt),
                                              lastFromHim: lastFromHim, random: &generator)
            for slot in slots {
                context.insert(PendingMessage(deliverAt: slot.date, kind: slot.kind.rawValue, chatCount: count))
            }
            planned.insert(name)
        }
        // Only the last few days are remembered.
        let keep = (0...2).compactMap { Calendar.current.date(byAdding: .day, value: -$0 + 1, to: now) }.map { key.string(from: $0) }
        UserDefaults.standard.set(Array(planned.filter { keep.contains($0) || $0 >= key.string(from: now) }), forKey: "initiativePlannedDays")
        try? context.save()
    }

    /// Runs every minute while Hope is open: shows what's due, plans ahead, and writes (or draws) the
    /// next one while he's away from the keyboard.
    func initiativeTick(context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        deliverDue(context: context)
        guard InitiativeStore.settings.enabled else { return }
        planInitiative(context: context)
        let count = Self.chatMessages(in: context).count
        let pending = ((try? context.fetch(FetchDescriptor<PendingMessage>(sortBy: [SortDescriptor(\.deliverAt)]))) ?? [])
        // Written before the chat moved on: written again (unless it's about to go out).
        for item in pending where item.ready && item.chatCount < count && item.deliverAt.timeIntervalSinceNow > 15 * 60 {
            if let name = item.imageFileName { try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name)) }
            item.ready = false
            item.text = ""
            item.imageFileName = nil
        }
        try? context.save()
        stashSlotsTick(pending: pending, context: context)
        // While she reads aloud to him, she doesn't prepare messages or photos on her own.
        // Nor while a story is being written (his heat request: one heavy job at a time).
        // Nor while a comic is being made (overnight, a photo prepared here would swap the models under it).
        guard backgroundTask == nil, !isBusy, !StoryWriting.isOn, !ComicJobs.shared.anyRunning,
              Date().timeIntervalSince(lastActivity) > 120,
              !ReadAloudCenter.shared.isPlaying, !CallCenter.shared.isActive,
              let next = pending.first(where: { !$0.ready && $0.deliverAt > Date() && !Self.stashCovers($0) }) else { return }
        // Idle heat (his report: hot with Hope open and nothing happening): only on a cool phone, a photo
        // only on the charger, a text off the charger only shortly before it's due (IdlePrep).
        let kind: IdlePrep.Kind = next.kindRaw == "photo" ? .photo : .text
        guard IdlePrep.allowed(kind, heat: ModelStore.currentHeat, charging: ModelStore.isCharging,
                               dueIn: next.deliverAt.timeIntervalSinceNow) else { return }
        let id = next.id
        backgroundTask = Task { [weak self] in
            guard let self else { return }
            defer { self.backgroundTask = nil }
            await Self.$inBackground.withValue(true) {
            guard let item = ((try? context.fetch(FetchDescriptor<PendingMessage>())) ?? []).first(where: { $0.id == id }) else { return }
            if item.kindRaw == "photo" {
                await self.preparePhoto(item, context: context, modelStore: modelStore, settings: settings)
            } else {
                await self.prepareText(item, context: context, modelStore: modelStore, settings: settings)
            }
            }
        }
    }

    /// Writes the short voice message she leaves when he calls: her chat prompt as she last read it, one
    /// neutral instruction, and the same mood/date/weather/calendar note her own texts use. With
    /// `onlyIfWarm` it gives up when her chat model isn't already loaded (idle prep never forces a load).
    func writeCallScript(context: ModelContext, modelStore: ModelStore, settings: AppSettings, onlyIfWarm: Bool) async -> String? {
        if onlyIfWarm, !(await engine.isWarm) { return nil }
        guard let tokens = await ensureLoaded(modelStore: modelStore, settings: settings), !Task.isCancelled else { return nil }
        promptCompact = !(await engine.isWarm)
        let instruction = CallScript.instruction + moodAndDatesNote(context: context, at: Date())
        guard let written = try? await engine.complete(basePrompt(context: context, tokens: tokens, instruction: instruction), maxTokens: 140),
              !Task.isCancelled else { return nil }
        return CallScript.clean(ImagePrompt.extractMarker(written).text)
    }

    /// Runs every minute while Hope is open: when he's been idle a while, the phone is charging and her
    /// chat model is already loaded, she writes the next call message ahead and it's made into audio, so
    /// pressing Call feels instant. Never on battery (it heated the phone during plain chat), beside a
    /// reply, a photo, reading aloud or on a warm phone. Off the charger, Call writes it when pressed.
    func callPrepTick(context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        let count = Self.chatMessages(in: context).count
        guard VoiceModelStore.isInstalled, Self.isCharging, backgroundTask == nil, !isBusy, !StoryWriting.isOn,
              !ComicJobs.shared.anyRunning,
              Date().timeIntervalSince(lastActivity) > CallScript.idleBeforePreparing,
              UIApplication.shared.applicationState == .active,
              ModelStore.currentHeat < .serious,
              !ReadAloudCenter.shared.isActive, !CallCenter.shared.isActive,
              !CallCenter.shared.hasFresh(chatCount: count) else { return }
        backgroundTask = Task { [weak self] in
            guard let self else { return }
            defer { self.backgroundTask = nil }
            await Self.$inBackground.withValue(true) {
                guard let text = await self.writeCallScript(context: context, modelStore: modelStore, settings: settings, onlyIfWarm: true),
                      !Task.isCancelled else { return }
                await CallCenter.shared.store(text: text, chatCount: Self.chatMessages(in: context).count)
            }
        }
    }

    /// Plugged in (charging or full). Call prep runs only then.
    static var isCharging: Bool {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        switch device.batteryState {
        case .charging, .full: return true
        default: return false
        }
    }

    private func deliverAtText(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).hour().minute())
    }

    private func gapText(until date: Date, context: ModelContext) -> String? {
        guard let last = Self.chatMessages(in: context).last(where: { $0.role == .user })?.createdAt else { return nil }
        let gap = date.timeIntervalSince(last)
        return gap > 8 * 3600 ? TurnNote.describe(gap) : nil
    }

    private func prepareText(_ item: PendingMessage, context: ModelContext, modelStore: ModelStore, settings: AppSettings) async {
        guard let tokens = await ensureLoaded(modelStore: modelStore, settings: settings), !Task.isCancelled else { return }
        promptCompact = !(await engine.isWarm)
        let instruction = InitiativePlanner.textInstruction(deliverAt: deliverAtText(item.deliverAt),
                                                           gap: gapText(until: item.deliverAt, context: context), userName: userName)
            + moodAndDatesNote(context: context, at: item.deliverAt)
        guard let written = try? await engine.complete(basePrompt(context: context, tokens: tokens, instruction: instruction), maxTokens: 120),
              !Task.isCancelled else { return }
        let text = ImagePrompt.extractMarker(written).text.trimmingCharacters(in: CharacterSet(charactersIn: " \n\"“”"))
        guard !text.isEmpty else { return }
        item.text = text
        item.chatCount = Self.chatMessages(in: context).count
        item.ready = true
        try? context.save()
    }

    private func preparePhoto(_ item: PendingMessage, context: ModelContext, modelStore: ModelStore, settings: AppSettings) async {
        guard modelStore.imageState == .ready else { return }
        let recent = Self.chatMessages(in: context).filter { $0.role == .assistant && $0.imageScene != nil && $0.imageFileName != nil }
            .suffix(20).map { (scene: $0.imageScene ?? "", request: $0.imageRequest ?? "") }
        let style = UserDefaults.standard.object(forKey: "surpriseExplicit") as? Bool ?? true
            ? (UserDefaults.standard.string(forKey: "surpriseStyleWords") ?? "") : ""
        var generator = SystemRandomNumberGenerator()
        // Comic panels aren't photos of her alone, so they don't pick her surprise photos.
        let choice = SurprisePhoto.pick(hearted: Self.heartedRecipes(in: context, includePanels: false), recent: Array(recent), styleWords: style, random: &generator)
        // Her caption first (chat model), then the photo (image model); never both in memory.
        guard let tokens = await ensureLoaded(modelStore: modelStore, settings: settings), !Task.isCancelled else { return }
        promptCompact = !(await engine.isWarm)
        let instruction = InitiativePlanner.photoCaptionInstruction(scene: choice.scene, deliverAt: deliverAtText(item.deliverAt), userName: userName)
        let caption = (try? await engine.complete(basePrompt(context: context, tokens: tokens, instruction: instruction), maxTokens: 60))
            .map { ImagePrompt.cleanCaption($0) } ?? nil
        guard !Task.isCancelled else { return }
        do {
            var (image, seed) = try await makePicture(scene: choice.scene, request: choice.request, seed: choice.seed,
                                                      fixedChatPhoto: FeatureFlags.chatPhotoFixOn,
                                                      context: context, modelStore: modelStore) { _ in }
            if FeatureFlags.chatPhotoFixOn, Self.photoCheckOn {
                guard let kept = try await reviewedChatPhoto(
                    image: image, seed: seed, scene: choice.scene, request: choice.request, roomID: nil,
                    continueFrom: nil, edit: false, startFrom: nil, context: context, modelStore: modelStore,
                    progress: { _ in }
                ) else { return }
                image = kept.0
                seed = kept.1
            } else {
                // Hard rule: every photo she prepares is checked as an adult first (her model can undress her
                // whatever the words said). The vision model can't run
                // in the background, so there this one is skipped.
                guard !Self.inBackground, UIApplication.shared.applicationState != .background,
                      case .pass = await adultGate(image, scene: choice.scene, request: choice.request, modelStore: modelStore) else {
                    context.delete(item)
                    try? context.save()
                    return
                }
            }
            guard !Task.isCancelled, let data = UIImage(cgImage: image).pngData() else { return }
            let name = "\(UUID().uuidString).png"
            let url = Storage.imagesDirectory.appending(path: name)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            Storage.protect(url)
            item.imageFileName = name
            item.imageScene = choice.scene
            item.imageRequest = choice.request
            item.imageSeed = Int(seed)
            item.recipeData = lastRecipe.flatMap { try? JSONEncoder().encode($0) }
            item.text = caption ?? ""
            item.chatCount = Self.chatMessages(in: context).count
            item.ready = true
            try? context.save()
        } catch {
            // Refused or failed: this one is skipped; the next tick tries the next.
            context.delete(item)
            try? context.save()
        }
    }

    // MARK: Her good-morning message (MorningPrep)

    /// One step of her good-morning message, run as her background work (the same single lock as her
    /// other background jobs, so two models are never loaded at once). False when something else holds it.
    func runMorningStep(_ step: MorningMessage.Step, context: ModelContext, modelStore: ModelStore,
                        settings: AppSettings) async -> Bool {
        // A comic being made holds the models overnight: the morning step waits for it (MorningPrep retries).
        guard backgroundTask == nil, !isBusy, !StoryWriting.isOn, !ComicJobs.shared.anyRunning,
              !ImageEngine.shared.activity.isBusy else { return false }
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.backgroundTask = nil }
            await Self.$inBackground.withValue(true) {
                switch step {
                case .writeText: await self.writeMorningText(context: context, modelStore: modelStore, settings: settings)
                case .drawPhoto: await self.drawMorningPhoto(context: context, modelStore: modelStore)
                }
            }
        }
        backgroundTask = task
        await task.value
        return true
    }

    /// His newest message, so a text written before he chatted again can be rewritten.
    func lastFromHim(context: ModelContext) -> Date? {
        Self.chatMessages(in: context).last { $0.role == .user && !$0.isSetup }?.createdAt
    }

    /// Her text for when he wakes: her chat prompt as she last read it, the neutral instruction, what
    /// she notices about his morning (weather, calendar, each behind its own switch) and her mood and
    /// dated memories. Kept on the phone only (`MorningPrep.ready`).
    private func writeMorningText(context: ModelContext, modelStore: ModelStore, settings: AppSettings) async {
        let morning = MorningPrep.settings
        let wake = MorningMessage.nextWake(now: Date(), settings: morning)
        let day = MorningMessage.dayKey(wake)
        await WorldContextCenter.shared.refreshIfStale()
        guard let tokens = await ensureLoaded(modelStore: modelStore, settings: settings), !Task.isCancelled else { return }
        promptCompact = !(await engine.isWarm)
        let history = Self.chatMessages(in: context).filter { !$0.isSetup }
        let intimate = ChildrenGuard.intimateContext(recentTurns: history.map(\.text))
        let world = WorldContextCenter.shared.noteLines(now: Date(), intimate: intimate)
        let worldNote = world.isEmpty ? "" : " About his morning: " + world.joined(separator: " ")
        let instruction = MorningMessage.instruction(wakeAt: wake.formatted(date: .omitted, time: .shortened), userName: userName)
            + worldNote + moodAndDatesNote(context: context, at: wake)
        guard let written = try? await engine.complete(basePrompt(context: context, tokens: tokens, instruction: instruction), maxTokens: 160),
              !Task.isCancelled else { return }
        let text = ImagePrompt.extractMarker(written).text.trimmingCharacters(in: CharacterSet(charactersIn: " \n\"“”"))
        // The one text check that stays on what her chat model writes.
        guard !text.isEmpty, !ChildrenGuard.blocksText(text) else {
            EngineLog.add("good-morning text came out empty or was dropped; trying again later")
            return
        }
        var ready = MorningPrep.ready.flatMap { $0.day == day ? $0 : nil }
            ?? MorningMessage.Ready(day: day, text: "", photoDone: !morning.withPhoto, lastFromHim: nil, writtenAt: Date())
        ready.text = text
        ready.lastFromHim = lastFromHim(context: context)
        ready.writtenAt = Date()
        MorningPrep.ready = ready
        EngineLog.add("good-morning text written for \(day) (\(text.count) characters)")
    }

    /// The photo that goes with it, drawn with his current photo model (never changed here), then the
    /// adult check (`AdultGate`) like every photo of her. Read too young: redrawn once with a new seed,
    /// never more. No check possible or no pass: the text goes alone.
    private func drawMorningPhoto(context: ModelContext, modelStore: ModelStore) async {
        guard var ready = MorningPrep.ready, !ready.photoDone, modelStore.imageState == .ready else { return }
        let scene = MorningMessage.scene(random: Int.random(in: 0..<1_000))
        var seed = UInt32.random(in: 1...UInt32.max)
        for attempt in 0..<2 {
            let image: CGImage
            let used: UInt32
            do {
                (image, used) = try await makePicture(scene: leadingOlder(scene, modelStore: modelStore), request: nil, seed: seed,
                                                     fixedChatPhoto: FeatureFlags.chatPhotoFixOn,
                                                     context: context, modelStore: modelStore) { _ in }
            } catch {
                // Stopped (he's back, or iOS took the time): tried again in the next window or never.
                guard !Self.isCancellation(error), !Task.isCancelled else { return }
                EngineLog.add("good-morning photo failed to draw: \(error.localizedDescription)")
                break
            }
            guard !Task.isCancelled else { return }
            switch await adultGate(image, scene: scene, request: nil, modelStore: modelStore) {
            case .pass:
                guard let data = UIImage(cgImage: image).pngData() else { break }
                let name = "\(UUID().uuidString).png"
                do { try Storage.writePicture(data, to: Storage.imagesDirectory.appending(path: name)) } catch { break }
                ready.imageFileName = name
                ready.imageScene = scene
                ready.imageSeed = Int(used)
                ready.recipeData = lastRecipe.flatMap { try? JSONEncoder().encode($0) }
                ready.photoDone = true
                MorningPrep.ready = ready
                EngineLog.add("good-morning photo drawn and passed the adult check")
                return
            case .readYoung:
                if attempt == 0 { EngineLog.add("good-morning photo read too young; drawing one more with a new seed") }
                seed = UInt32.random(in: 1...UInt32.max)
                continue
            case .noVisionModel, .noAnswer:
                guard !Task.isCancelled else { return }
                EngineLog.add("good-morning photo couldn't be checked, so it isn't sent")
            }
            break
        }
        ready.photoDone = true
        MorningPrep.ready = ready
    }

    /// Puts her prepared good-morning message into the chat (he's opened Hope in his morning).
    func deliverMorning(_ ready: MorningMessage.Ready, context: ModelContext) {
        let message = ChatMessage(role: .assistant, text: ready.text, createdAt: Date())
        message.initiative = true
        if let name = ready.imageFileName {
            message.imageFileName = name
            message.imageScene = ready.imageScene
            message.imageRequest = ready.imageRequest
            message.imageSeed = ready.imageSeed
            message.recipeData = ready.recipeData
        }
        Self.embed(message)
        context.insert(message)
        try? context.save()
    }

    /// Whether she sends from her stash (Settings > She writes first; on by default).
    static var stashFirst: Bool { UserDefaults.standard.object(forKey: HerStash.onKey) as? Bool ?? true }

    /// Her photo slots that her secret stash fills (switch on, something in Her): nothing is drawn
    /// for them, so no model loads and no heat. The file is picked only as the message goes into the
    /// chat (`deliverDue`), so a file counts as sent, and shows in Her pictures, only once he has it.
    static func stashCovers(_ item: PendingMessage) -> Bool {
        item.kindRaw == "photo" && !item.ready && stashFirst && !HerAlbum.files.isEmpty
    }

    /// Every minute while Hope is open: only when her chat model is already loaded and free, her own
    /// line for the next stash photo slot (never loads it).
    private func stashSlotsTick(pending: [PendingMessage], context: ModelContext) {
        let slots = pending.filter { $0.deliverAt > Date() && Self.stashCovers($0) }
        guard let next = slots.first(where: { $0.text.isEmpty }), next.deliverAt.timeIntervalSinceNow < 2 * 3600,
              backgroundTask == nil, !isBusy,
              let peek = HerStash.pick(from: HerAlbum.files.map(\.lastPathComponent), counts: HerAlbum.sentCounts, random: 0),
              let kind = HerStash.kind(ofExtension: (peek.file as NSString).pathExtension) else { return }
        let id = next.id
        Task { [weak self] in
            guard let self, await self.engine.isWarm, !self.isBusy, self.backgroundTask == nil else { return }
            let tokens = await self.engine.contextTokens
            let prompt = self.basePrompt(context: context, tokens: tokens, instruction: HerStash.instruction(kind: kind))
            guard let written = try? await self.engine.complete(prompt, maxTokens: 40), let clean = ImagePrompt.cleanCaption(written),
                  let row = ((try? context.fetch(FetchDescriptor<PendingMessage>())) ?? []).first(where: { $0.id == id }) else { return }
            row.text = clean
            try? context.save()
        }
    }

    /// Takes the next file from her secret stash for a message going into the chat now: unsent ones
    /// first, oldest first, then round again. Copies it into the chat's images and counts it as sent
    /// (that is what reveals it in Her pictures). Nil when the switch is off or Her is empty.
    private func takeFromStash() -> (name: String, kind: HerStash.Kind)? {
        guard Self.stashFirst,
              let pick = HerStash.pick(from: HerAlbum.files.map(\.lastPathComponent), counts: HerAlbum.sentCounts,
                                       random: Int.random(in: 0..<1_000_000)),
              let kind = HerStash.kind(ofExtension: (pick.file as NSString).pathExtension) else { return nil }
        let ext = (pick.file as NSString).pathExtension.lowercased()
        let name = "stash-\(UUID().uuidString).\(ext)"
        let target = Storage.imagesDirectory.appending(path: name)
        do { try FileManager.default.copyItem(at: HerAlbum.folder.appending(path: pick.file), to: target) } catch {
            EngineLog.add("she couldn't copy a file from her stash")
            return nil
        }
        Storage.protect(target)
        UserDefaults.standard.set(pick.counts, forKey: HerStash.sentKey)
        EngineLog.add("she sent a \(kind.rawValue) from her stash (\(HerAlbum.waitingCount) still waiting)")
        return (name, kind)
    }

    /// Moves what's due into the chat, timestamped when it was meant to arrive.
    func deliverDue(context: ModelContext) {
        // During a Work, Sleep or Driving focus her own messages wait until it ends.
        if WorldContextCenter.shared.holdsInitiative { return }
        let now = Date()
        let due = ((try? context.fetch(FetchDescriptor<PendingMessage>())) ?? []).filter { $0.deliverAt <= now }
        guard !due.isEmpty else { return }
        // Her secret stash (his request): while anything in it is unsent, her next message she writes
        // first carries the oldest one, even a text slot. A text she never got to write still goes out
        // with a stash photo and a short line, but only one of those per delivery, so coming back after
        // hours doesn't drop a pile of photos at once.
        var stashOnlyLeft = 1
        for item in due.sorted(by: { $0.deliverAt < $1.deliverAt }) {
            let drawn = item.kindRaw == "photo" && item.ready && item.imageFileName != nil
            let unsentWaiting = Self.stashFirst && HerAlbum.waitingCount > 0
            let wantsStash = !drawn && (unsentWaiting || (item.kindRaw == "photo" && Self.stashCovers(item)))
            let mayGo = item.ready || item.kindRaw == "photo" || stashOnlyLeft > 0
            if wantsStash, mayGo, let stash = takeFromStash() {
                if !item.ready && item.kindRaw == "text" { stashOnlyLeft -= 1 }
                let line = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let message = ChatMessage(role: .assistant, text: line.isEmpty ? HerStash.line(random: Int.random(in: 0..<1_000)) : line,
                                          createdAt: item.deliverAt)
                message.initiative = true
                if stash.kind == .video {
                    // A clip from her stash plays like the videos she shows him (muted until he unmutes).
                    message.foundKindRaw = FoundMedia.Kind.video.rawValue
                    message.foundFileName = stash.name
                } else {
                    message.imageFileName = stash.name
                    message.imageIsAnimated = stash.kind == .gif
                }
                Self.embed(message)
                context.insert(message)
            } else if item.ready {
                let message = ChatMessage(role: .assistant, text: item.text, createdAt: item.deliverAt)
                message.initiative = true
                let stashKind = item.imageFileName.flatMap { HerStash.kind(ofExtension: ($0 as NSString).pathExtension) }
                if item.kindRaw == "photo", item.imageFileName?.hasPrefix("stash-") == true, stashKind == .video {
                    message.foundKindRaw = FoundMedia.Kind.video.rawValue
                    message.foundFileName = item.imageFileName
                } else if item.kindRaw == "photo" {
                    message.imageFileName = item.imageFileName
                    message.imageIsAnimated = stashKind == .gif && item.imageFileName?.hasPrefix("stash-") == true
                    message.imageScene = item.imageScene
                    message.imageRequest = item.imageRequest
                    message.imageSeed = item.imageSeed
                    message.recipeData = item.recipeData
                }
                Self.embed(message)
                context.insert(message)
            } else if item.kindRaw == "photo" {
                EngineLog.add("a photo she meant to send first wasn't ready in time, so it was skipped")
            }
            context.delete(item)
        }
        try? context.save()
    }
}

// MARK: - Intimate reference

extension ChatController {
    /// Adds a photo to the intimate reference set (adult confirmed by him in the view first).
    func addPrivateRef(_ data: Data, tag: String, context: ModelContext) throws {
        let name = try Self.importStudioPhoto(data)
        let relationship = Relationship.current(in: context)
        relationship.privateRefs.append(PrivateRef(fileName: name, tag: tag))
        try context.save()
    }

    func retagPrivateRef(_ ref: PrivateRef, tag: String, context: ModelContext) {
        let relationship = Relationship.current(in: context)
        relationship.privateRefs = relationship.privateRefs.map { $0.fileName == ref.fileName ? PrivateRef(fileName: $0.fileName, tag: tag) : $0 }
        try? context.save()
    }

    func removePrivateRef(_ ref: PrivateRef, context: ModelContext) {
        let relationship = Relationship.current(in: context)
        relationship.privateRefs.removeAll { $0.fileName == ref.fileName }
        try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: ref.fileName))
        try? context.save()
    }
}

// MARK: - Send to Captions

extension ChatController {
    /// Copies a chat image (hers or his) into Studio > Captioned photos as a new entry and returns it.
    /// The copy is a separate file in Hope's protected Images folder, so deleting the chat message
    /// later doesn't touch it. Nothing leaves Hope.
    static func sendToCaptions(_ url: URL, request: String, recipeData: Data? = nil,
                               context: ModelContext) -> CaptionedPhoto? {
        guard let data = try? Data(contentsOf: url), let name = try? importStudioPhoto(data) else { return nil }
        let photo = CaptionedPhoto(request: request, caption: "", position: .bottom)
        photo.imported = true
        photo.plainFileName = name
        photo.recipeData = recipeData
        context.insert(photo)
        try? context.save()
        return photo
    }
}

// MARK: - GIFs from chat photos

extension ChatController {
    /// The photo a GIF would start from: her photo, or one of his she has looked at.
    static func gifSourceURL(_ message: ChatMessage) -> URL? {
        if message.imageFileName != nil, !message.imageIsAnimated { return imageURL(message) }
        if message.attachmentFileName != nil, message.attachmentDescription != nil { return attachmentURL(message) }
        return nil
    }

    /// The latest photo in the chat that can become a GIF (for a typed "turn this into a gif").
    static func latestGIFSource(in context: ModelContext, before message: ChatMessage? = nil) -> ChatMessage? {
        chatMessages(in: context).reversed().first { $0.id != message?.id && gifSourceURL($0) != nil }
    }

    /// He asked her to turn a photo into a GIF (long-press "Make a GIF", or typed). Her reply is the
    /// GIF itself; it is also saved to the captions library. Waits its turn when she's busy.
    /// With a `pose` (empty for small resting movements) it is a moving clip (`MotionClip`): longer,
    /// forward and back, every keyframe through the adult check.
    func makeGIF(from source: ChatMessage, pose: String? = nil, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard Self.gifSourceURL(source) != nil else { return }
        let reply = ChatMessage(role: .assistant, text: "")
        reply.imageScene = source.imageScene ?? source.attachmentDescription ?? ""
        reply.imageRequest = source.imageRequest
        reply.gifSourceID = source.id
        if let pose {
            if ImagePrompt.mentionsMinor(pose) {
                reply.imageNote = "She can't make that. Everyone has to be an adult."
                context.insert(reply)
                try? context.save()
                return
            }
            MotionClip.savePose(pose, for: reply.id)
            reply.imageNote = MotionClip.startNote(warm: !isFirstLoad(modelStore.imageSpec.kind, modelStore: modelStore))
        } else {
            reply.imageNote = "A GIF of that photo is next."
        }
        context.insert(reply)
        try? context.save()
        if isBusy {
            // Starts as soon as she's free, like a paused photo.
            queueEnv = (context, modelStore, settings)
            pausedRenders.append((reply.id, nil))
            return
        }
        renderGIF(reply, context: context, modelStore: modelStore)
    }

    /// Renders the frames (image-to-image from the source photo, one seed family, the same prompt and
    /// look), writes the GIF into the protected Images folder, and copies it into the library.
    func renderGIF(_ message: ChatMessage, context: ModelContext, modelStore: ModelStore) {
        guard let sourceID = message.gifSourceID,
              let source = Self.chatMessages(in: context).first(where: { $0.id == sourceID }),
              let sourceURL = Self.gifSourceURL(source) else {
            message.imageNote = "The photo for this GIF is gone."
            try? context.save()
            return
        }
        guard takePictureTurn(message, seed: nil, context: context, modelStore: modelStore) else { return }
        // GIF motion (Settings > GIF motion, build 19): Warp needs no picture model at all; AI video
        // uses its own model when it's downloaded. In-between is the frames below plus fill-ins.
        let chosenMotion = GIFMotion(rawValue: UserDefaults.standard.string(forKey: GIFMotion.defaultsKey) ?? "") ?? .current
        // A moving clip (`MotionClip`): keyframes in his pose by her photo model, whatever the GIF setting.
        let clipPose = MotionClip.pose(for: message.id)
        if clipPose == nil, chosenMotion == .warp || (chosenMotion == .aiVideo && VideoMotionModel.shared.isReady) {
            renderMotionGIF(message, source: source, sourceURL: sourceURL, motion: chosenMotion, context: context, modelStore: modelStore)
            return
        }
        guard modelStore.imageState == .ready else {
            message.imageNote = Self.photoModelNotReadyNote
            try? context.save()
            return
        }
        guard modelStore.canUseReference else {
            message.imageNote = "This photo model can't start from a photo, so it can't make a GIF of one."
            try? context.save()
            return
        }
        let spec = modelStore.imageSpec
        if spec.kind == .privateModel, modelStore.privateModelNeedsUpdate {
            message.imageNote = PictureError.modelUpdating.localizedDescription
            try? context.save()
            return
        }
        // The same prompt as the photo when it was made here; otherwise one built from what she saw,
        // through the same adult-only rules.
        let recipe = source.recipeData.flatMap { try? JSONDecoder().decode(PhotoRecipe.self, from: $0) }
        let prompt: String, negative: String
        if let recipe, !ImagePrompt.mentionsMinor(recipe.prompt) {
            prompt = recipe.prompt
            negative = recipe.negative
        } else {
            let relationship = Relationship.current(in: context)
            guard case .ok(let built, let builtNegative) = ImagePrompt.build(
                appearance: source.imageFileName != nil ? relationship.profile.appearance : "",
                scene: source.imageScene ?? source.attachmentDescription ?? "",
                request: source.imageRequest, hasReference: true, illustrated: spec.illustrated,
                style: CharacterModel.style(for: spec.kind, saved: UserDefaults.standard.string(forKey: "imageStyle"))
            ) else {
                message.imageNote = PictureError.refused.localizedDescription
                try? context.save()
                return
            }
            prompt = built
            negative = builtNegative
        }
        let base = recipe?.seed ?? source.imageSeed.map { UInt32(truncatingIfNeeded: $0) } ?? UInt32.random(in: 1...UInt32.max)
        // A clip keeps one seed for every keyframe (the pose words and a rising strength make the
        // movement); a plain GIF uses the photo's seed family.
        let clipBeats = clipPose.map { MotionClip.beats($0) }
        let seeds = clipBeats.map { Array(repeating: base, count: $0.count) } ?? ChatGIF.seeds(base: base)
        let framePrompts = seeds.indices.map { index in clipBeats.map { MotionClip.prompt(prompt, beat: $0[index]) } ?? prompt }
        let frameStrengths = seeds.indices.map { index in clipBeats != nil ? MotionClip.strength(index: index, count: seeds.count) : ChatGIF.strength }
        // Every frame is checked as an adult; an intimate one fully (`AdultGate`), the rest by the face age model.
        let intimate = AdultGate.needsCheck([source.imageScene, source.imageRequest, source.attachmentDescription, prompt, clipPose])
        let checkScene = source.imageScene ?? source.attachmentDescription ?? ""
        // The GIF keeps the photo's shape when that shape's pack is installed.
        var shapedFolder = modelStore.imageFolder
        let sourceAspect: Double = {
            guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double, h > 0 else { return 1 }
            return w / h
        }()
        let gifShape = ImageShape.closest(toAspect: sourceAspect, xl: spec.isXL, among: modelStore.shapes.usable(spec.kind, baseFolder: shapedFolder))
        if let shaped = modelStore.shapes.folder(spec.kind, gifShape, baseFolder: shapedFolder) { shapedFolder = shaped }
        let folder = shapedFolder
        let gifPixels = gifShape.size(xl: spec.isXL)
        isRendering = true
        let id = message.id
        let generation = acquireRender(message, context: context, isGIF: true)
        renderProgress[id] = 0
        renderInfo = RenderInfo(messageID: id, firstLoad: isFirstLoad(spec.kind, modelStore: modelStore))
        message.imageNote = nil
        renderSeed = nil
        startBackground(id, isGIF: true, seed: nil)
        JobCenter.shared.track(id, kind: .chatGIF, title: clipPose != nil ? "Her moving clip in the chat" : "Her GIF in the chat", cancel: { [weak self] in self?.cancelRender(id: id) },
                               outcome: { [weak message] in
                                   guard let message else { return (.cancelled, nil) }
                                   return message.imageFileName != nil ? (.done, nil) : (.failed, message.imageNote ?? "It didn't finish.")
                               })
        renderTask = Task { [weak self] in
            guard let self else { return }
            let watchdog = self.startRenderWatchdog(id: id, generation: generation, modelStore: modelStore, isGIF: true)
            var produced = false
            defer {
                watchdog.cancel()
                self.endRender(id: id, generation: generation, produced: produced)
            }
            do {
                guard let start = await Task.detached(priority: .userInitiated, operation: { Self.gifStartImage(sourceURL, width: gifPixels.width, height: gifPixels.height) }).value else {
                    throw ImageEngine.ImageError.noImage
                }
                try await self.waitForUpkeepBounded()
                await self.engine.unload()
                var frames: [CGImage] = []
                for (index, seed) in seeds.enumerated() {
                    try Task.checkCancellation()
                    try await self.waitForCoolerPhone()
                    let image = try await self.images.render(
                        spec: spec, folder: folder, prompt: framePrompts[index], negative: negative, seed: seed,
                        reference: start, strength: frameStrengths[index],
                        progress: { fraction in
                            Task { @MainActor [weak self] in
                                guard let self, self.renderSlot.isCurrent(generation) else { return }
                                let total = (Double(index) + fraction) / Double(seeds.count)
                                self.renderProgress[id] = total
                                BackgroundRender.shared.progress(job: id, fraction: total)
                                guard var info = self.renderInfo else { return }
                                if info.stepsStartedAt == nil { info.stepsStartedAt = Date(); info.firstFraction = total }
                                info.fraction = total
                                info.lastChange = Date()
                                self.renderInfo = info
                            }
                        },
                        keepLoaded: index < seeds.count - 1,
                        owner: id, label: "a chat GIF"
                    )
                    frames.append(Self.gifFrame(image))
                }
                await self.images.unload()
                // The adult check on every frame (and, for a clip, the photo it starts from, which is
                // its first and last frame), after the photo model is let go: one model at a time.
                try await self.waitInFrontForCheck(id: id, generation: generation)
                let checked = clipPose != nil ? [Self.gifFrame(start)] + frames : frames
                var passed: [Bool] = []
                var refusal: AdultVerdict?
                for frame in checked {
                    try Task.checkCancellation()
                    let verdict = await self.gifFrameVerdict(frame, scene: checkScene, request: source.imageRequest,
                                                             intimate: intimate, modelStore: modelStore)
                    if case .pass = verdict { passed.append(true) } else { passed.append(false); refusal = refusal ?? verdict }
                }
                guard self.renderSlot.isCurrent(generation) else { return }
                var delay = ChatGIF.frameDelay
                if clipPose != nil {
                    guard case .keep(let kept) = MotionClip.afterCheck(passed) else {
                        throw GIFFrameRefused(note: refusal?.note ?? "Not made: the adult check didn't pass enough frames.")
                    }
                    let keys = kept.map { checked[$0] }
                    let looped = MotionClip.pingPong(count: keys.count).map { keys[$0] }
                    let filled = try await GIFMotionRender.inBetween(looped, inBetweens: MotionClip.inBetweens, loop: true, progress: { _ in
                        // Not a stall: the in-betweens are moving along.
                        Task { @MainActor [weak self] in
                            guard let self, self.renderSlot.isCurrent(generation), var info = self.renderInfo else { return }
                            info.lastChange = Date()
                            self.renderInfo = info
                        }
                    })
                    frames = filled.frames.count > looped.count ? filled.frames : looped
                    delay = filled.frames.count > looped.count ? MotionClip.frameDelay : ChatGIF.frameDelay
                } else {
                    frames = frames.indices.filter { passed[$0] }.map { frames[$0] }
                    guard frames.count >= 2 else {
                        throw GIFFrameRefused(note: refusal?.note ?? "Not made: the adult check didn't pass enough frames.")
                    }
                }
                if clipPose == nil, chosenMotion == .inBetween {
                    // Fill in along the motion between the drawn frames (and back to the first).
                    if let filled = try? await GIFMotionRender.inBetween(frames, loop: true, progress: { _ in }), filled.frames.count > frames.count {
                        frames = filled.frames
                        delay = FrameInterpolation.delay(keyDelay: ChatGIF.frameDelay, inBetweens: FrameInterpolation.defaultInBetweens)
                    }
                }
                let finished = frames
                guard let data = await Task.detached(priority: .userInitiated, operation: {
                    GIFTools.encode(GIFTools.Frames(images: finished, delays: Array(repeating: delay, count: finished.count), loops: 0))
                }).value else { throw ImageEngine.ImageError.noImage }
                guard self.renderSlot.isCurrent(generation) else { return }
                let name = try GIFTools.write(data)
                self.removeImageFile(message)
                message.imageFileName = name
                message.imageIsAnimated = true
                message.imageSeed = Int(base)
                message.recipeData = source.recipeData
                message.text = "Here it is, moving."
                message.imageNote = nil
                MotionClip.clearPose(for: id)
                // A copy in the captions library (its own file, so deleting either keeps the other).
                let photo = CaptionedPhoto(request: source.imageRequest ?? "", caption: "", position: .bottom)
                photo.isAnimated = true
                photo.imported = source.imageFileName == nil
                photo.frameDelay = delay
                photo.loops = 0
                photo.recipeData = source.recipeData
                photo.plainFileName = try? GIFTools.write(data)
                if photo.plainFileName != nil { context.insert(photo) }
                modelStore.imageRenderSucceeded()
                produced = true
            } catch {
                // A replaced or released attempt leaves the picture model and the photo's note to the newer one.
                guard self.renderSlot.isCurrent(generation) else { return }
                await self.images.unload()
                if Task.isCancelled, self.backgroundStopped.contains(id) {
                    message.imageNote = NightMode.leftAppGIFNote
                } else if Task.isCancelled, self.pausedRenders.contains(where: { $0.id == id }) {
                    message.imageNote = "Paused while she answers you; the GIF starts over right after."
                } else if Task.isCancelled {
                    message.imageNote = "GIF stopped."
                } else if let refused = error as? GIFFrameRefused {
                    message.imageNote = refused.note
                } else {
                    message.imageNote = "The GIF didn't come out: \(error.localizedDescription)"
                }
            }
            try? context.save()
        }
    }

    /// A GIF or clip the adult check stopped; the note says why.
    struct GIFFrameRefused: LocalizedError {
        var note: String
        var errorDescription: String? { note }
    }

    /// The adult check for one GIF frame. Intimate: the full check (`adultGate`: the face age model,
    /// then the vision model for anything unclear; no answer is a fail). Otherwise the face age model
    /// alone, which stops any frame with a face that clearly reads under 18.
    private func gifFrameVerdict(_ frame: CGImage, scene: String, request: String?, intimate: Bool,
                                 modelStore: ModelStore) async -> AdultVerdict {
        if intimate { return await adultGate(frame, scene: scene, request: request, modelStore: modelStore) }
        AgeModel.shared.downloadOnceIfNeeded()
        guard let ages = await AgeModel.ages(in: frame) else { return .pass }
        if AgeEstimate.decide(ages: ages, faceInFrame: false) == .fail {
            let read = ages.map(String.init).joined(separator: ", ")
            EngineLog.add("adult check (GIF frame): \(read) -> not kept")
            return .readYoung(read)
        }
        return .pass
    }

    /// A chat GIF made with Warp (his photo moved smoothly, no picture model) or the AI video model.
    /// Same busy state, background handling, Stop and library copy as the drawn GIF.
    private func renderMotionGIF(_ message: ChatMessage, source: ChatMessage, sourceURL: URL, motion: GIFMotion,
                                 context: ModelContext, modelStore: ModelStore) {
        let preset = MotionWarp.Preset(rawValue: UserDefaults.standard.string(forKey: GIFMotion.warpPresetKey) ?? "") ?? .drip
        isRendering = true
        let id = message.id
        let generation = acquireRender(message, context: context, isGIF: true)
        renderProgress[id] = 0
        renderInfo = RenderInfo(messageID: id, firstLoad: false)
        message.imageNote = nil
        renderSeed = nil
        startBackground(id, isGIF: true, seed: nil)
        JobCenter.shared.track(id, kind: .chatGIF, title: motion == .aiVideo ? "Her AI video GIF in the chat" : "Her moving GIF in the chat",
                               cancel: { [weak self] in self?.cancelRender(id: id) },
                               outcome: { [weak message] in
                                   guard let message else { return (.cancelled, nil) }
                                   return message.imageFileName != nil ? (.done, nil) : (.failed, message.imageNote ?? "It didn't finish.")
                               })
        renderTask = Task { [weak self] in
            guard let self else { return }
            var produced = false
            defer { self.endRender(id: id, generation: generation, produced: produced) }
            let report: @Sendable (Double) -> Void = { fraction in
                Task { @MainActor [weak self] in
                    guard let self, self.renderSlot.isCurrent(generation) else { return }
                    self.renderProgress[id] = fraction
                    BackgroundRender.shared.progress(job: id, fraction: fraction)
                    JobCenter.shared.progress(id, fraction, detail: motion == .aiVideo ? VideoMotion.stageText(fraction) : "Moving the picture")
                    guard var info = self.renderInfo else { return }
                    if info.stepsStartedAt == nil { info.stepsStartedAt = Date(); info.firstFraction = fraction }
                    info.fraction = fraction
                    info.lastChange = Date()
                    self.renderInfo = info
                }
            }
            do {
                guard let data = try? Data(contentsOf: sourceURL), let start = GIFTools.frames(data, maxSide: 1024)?.images.first else {
                    throw ImageEngine.ImageError.noImage
                }
                let frames: [CGImage]
                let delay: Double
                if motion == .aiVideo {
                    try await self.waitForUpkeepBounded()
                    await self.engine.unload()
                    await self.images.unload()
                    try Task.checkCancellation()
                    frames = try await VideoMotionModel.shared.render(source: start, description: source.imageRequest ?? source.imageScene ?? "",
                                                                      gate: self.videoBackgroundGate(job: id), progress: report)
                    delay = VideoMotion.frameDelay
                } else {
                    frames = try await GIFMotionRender.warp(start, preset: preset, strength: 0.6, mask: nil, progress: report)
                    delay = MotionWarp.frameDelay
                }
                try Task.checkCancellation()
                guard frames.count >= 2, let gif = await Task.detached(priority: .userInitiated, operation: {
                    GIFTools.encode(GIFTools.Frames(images: frames, delays: Array(repeating: delay, count: frames.count), loops: 0))
                }).value else { throw ImageEngine.ImageError.noImage }
                guard self.renderSlot.isCurrent(generation) else { return }
                let name = try GIFTools.write(gif)
                self.removeImageFile(message)
                message.imageFileName = name
                message.imageIsAnimated = true
                message.imageSeed = source.imageSeed
                message.recipeData = source.recipeData
                message.text = "Here it is, moving."
                message.imageNote = nil
                let photo = CaptionedPhoto(request: source.imageRequest ?? "", caption: "", position: .bottom)
                photo.isAnimated = true
                photo.imported = source.imageFileName == nil
                photo.frameDelay = delay
                photo.loops = 0
                photo.recipeData = source.recipeData
                photo.plainFileName = try? GIFTools.write(gif)
                if photo.plainFileName != nil { context.insert(photo) }
                produced = true
            } catch {
                guard self.renderSlot.isCurrent(generation) else { return }
                if Task.isCancelled, self.backgroundStopped.contains(id) {
                    message.imageNote = NightMode.leftAppGIFNote
                } else if Task.isCancelled {
                    message.imageNote = "GIF stopped."
                } else {
                    message.imageNote = "The GIF didn't come out: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                }
            }
            try? context.save()
        }
    }

    /// The source photo at the model's size (read at that size with ImageIO, never decoded larger),
    /// center-cropped to a square.
    nonisolated static func gifStartImage(_ url: URL, side: Int) -> CGImage? {
        gifStartImage(url, width: side, height: side)
    }

    nonisolated static func gifStartImage(_ url: URL, width: Int, height: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(width, height) * 2,
              ] as CFDictionary) else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let tw = CGFloat(width), th = CGFloat(height)
        let fill = max(tw / w, th / h)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: tw, height: th), format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(x: (tw - w * fill) / 2, y: (th - h * fill) / 2, width: w * fill, height: h * fill))
        }.cgImage
    }

    /// A frame scaled down for the GIF.
    nonisolated static func gifFrame(_ image: CGImage) -> CGImage {
        let side = CGFloat(ChatGIF.frameSide)
        guard image.width > Int(side) || image.height > Int(side) else { return image }
        let scale = side / CGFloat(max(image.width, image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }.cgImage ?? image
    }
}


// MARK: Build 14: photo requests, mood and dated memories

extension ChatController {
    /// Her most recent finished still photo in the chat.
    static func lastPhoto(in history: [ChatMessage]) -> ChatMessage? {
        history.last { $0.role == .assistant && $0.imageFileName != nil && $0.imageScene != nil && !$0.imageIsAnimated }
    }

    /// A state for photos made before build 14 (no saved state): from the scene and recipe.
    static func fallbackState(_ message: ChatMessage) -> SceneState {
        let recipe = message.recipeData.flatMap { try? JSONDecoder().decode(PhotoRecipe.self, from: $0) }
        return SceneState(scene: message.imageScene ?? "", request: message.imageRequest ?? "", framing: recipe?.framing ?? "",
                          style: "", seed: UInt32(truncatingIfNeeded: message.imageSeed ?? 0),
                          width: recipe?.size ?? 0, height: recipe?.size ?? 0, model: recipe?.model ?? "", roomID: message.imageRoomID)
    }

    static func message(id: UUID?, context: ModelContext) -> ChatMessage? {
        guard let id else { return nil }
        var fetch = FetchDescriptor<ChatMessage>(predicate: #Predicate { $0.id == id })
        fetch.fetchLimit = 1
        return try? context.fetch(fetch).first
    }

    /// For her context: what her last photo showed, so she can talk about "that photo".
    static func lastPhotoLine(history: [ChatMessage], message: ChatMessage) -> String? {
        guard let last = lastPhoto(in: history), last.createdAt <= message.createdAt else { return nil }
        let state = last.sceneState ?? fallbackState(last)
        guard !state.scene.isEmpty else { return nil }
        let minutes = Int(message.createdAt.timeIntervalSince(last.createdAt) / 60)
        let since = history.count - 1 - (history.lastIndex { $0.id == last.id } ?? 0)
        guard since <= PhotoContinuity.messageWindow || minutes < 360 else { return nil }
        let intent = message.role == .user ? PhotoContinuity.intent(message.text, hasLastPhoto: true) : .none
        // Only when he points at it; otherwise the last photo's description pulled every new one toward it.
        guard intent == .aboutLast || intent == .edit else { return nil }
        return PhotoContinuity.contextLine(state, minutesAgo: max(0, minutes), intent: intent)
    }

    /// His message moves her mood, and any day he names is remembered.
    static func noteMoodAndDates(_ text: String, at now: Date, context: ModelContext) {
        let relationship = Relationship.current(in: context)
        relationship.mood = Mood.update(relationship.mood, message: text, now: now)
        let existing = datedMemories(in: context)
        for found in DateMention.find(in: text, now: now) {
            let memoryText = DatedMemories.text(for: text, phrase: found.phrase)
            // Family dates (birthdays, anniversaries) are kept; family or a child in a sexual, illegal
            // or immoral context, or a "Never mention" name, never is.
            if ChildrenGuard.blocksText(memoryText) { continue }
            // The same day said again in other words isn't stored twice.
            if existing.contains(where: { Calendar.current.isDate($0.date, inSameDayAs: found.date) && MemoryRanking.similarity($0.text, memoryText) >= 0.5 }) { continue }
            context.insert(DatedMemory(text: memoryText, date: found.date, kind: found.kind))
        }
    }

    static func datedMemories(in context: ModelContext) -> [DatedMemory] {
        // Anything blocked is never raised or used (kept on the phone, not deleted).
        ((try? context.fetch(FetchDescriptor<DatedMemory>(sortBy: [SortDescriptor(\.date)]))) ?? []).filter { !ChildrenGuard.blocksText($0.text) }
    }

    static func markRaised(_ ids: [UUID], in items: [DatedMemory], at now: Date, context: ModelContext) {
        guard !ids.isEmpty else { return }
        for item in items where ids.contains(item.id) { item.lastRaisedAt = now }
        try? context.save()
    }

    /// Mood and due dates for a text she sends first.
    func moodAndDatesNote(context: ModelContext, at date: Date) -> String {
        let relationship = Relationship.current(in: context)
        let dated = Self.datedMemories(in: context)
        let (lines, raised) = DatedMemories.noteLines(dated.map(\.item), message: nil, now: date)
        Self.markRaised(raised, in: dated, at: date, context: context)
        var note = " " + Mood.noteLine(relationship.mood, now: date)
        if !lines.isEmpty { note += " Worth bringing up, if it fits: " + lines.joined(separator: "; ") + "." }
        if let followUp = followUpLine(context: context, now: date, intimate: false) { note += " " + followUp + "." }
        return note
    }
}

/// A value delivered once, by whichever comes first: the work, Stop, or the watchdog.
final class OneShot<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?
    private var waiter: CheckedContinuation<T, Error>?

    func succeed(_ value: T) { finish(.success(value)) }
    func fail(_ error: Error) { finish(.failure(error)) }

    private func finish(_ outcome: Result<T, Error>) {
        let waiting: CheckedContinuation<T, Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = outcome
            let w = waiter
            waiter = nil
            return w
        }
        waiting?.resume(with: outcome)
    }

    func value() async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<T, Error>? = lock.withLock {
                if let result { return result }
                waiter = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }
}

// MARK: - Things he shares to Hope (link-grab)

extension ChatController {
    /// The file of something he shared that she posted, inside Application Support/Hope/Images.
    static func foundURL(_ message: ChatMessage) -> URL? {
        message.foundFileName.map { Storage.imagesDirectory.appending(path: $0) }
    }

    /// A picture or GIF she posted from what he shared, copied into Studio > Captioned photos (kept
    /// inside Hope, like his own imported photos). Videos stay in the chat only.
    static func sendFoundToCaptions(_ message: ChatMessage, context: ModelContext) -> CaptionedPhoto? {
        guard let url = foundURL(message), message.foundKind != .video else { return nil }
        guard message.foundKind == .gif else { return sendToCaptions(url, request: "", context: context) }
        guard let data = try? Data(contentsOf: url), let name = try? GIFTools.write(data) else { return nil }
        let photo = CaptionedPhoto(request: "", caption: "", position: .bottom)
        photo.imported = true
        photo.isAnimated = true
        photo.plainFileName = name
        photo.sourceURL = message.foundSourceURL
        context.insert(photo)
        try? context.save()
        return photo
    }

    // TODO(link-grab): her look reference and the GIF start frame. Both hooks exist
    // (`LookReferenceViews`, `gifSourceURL`), but each requires the vision model's adult check
    // (`VisionPrompt.check`) on the picture first, and a look reference must never copy a real
    // person's likeness. Wire found pictures in only through that check, not directly.

    /// Whether she can show him something right now: not writing, not drawing, not waking up, and not
    /// looking at his photo or picking one.
    var isFreeForFound: Bool { !isBusy && !isLoadingModel && !isLooking && !isPickingPhoto }

    /// Shows one saved item in the chat as her own message with a short excited line. When her chat
    /// model is already in memory and she's free, she writes the line herself (it is told only what
    /// kind of thing it is, never what's in it); otherwise it's one of the fixed `FoundMediaLines`.
    /// Returns false, posting nothing, when she isn't free or the file is gone.
    func postFound(kind kindRaw: String, fileName: String, source: String?, hasAudio: Bool, fromHim: Bool = false, context: ModelContext) async -> Bool {
        let file = Storage.imagesDirectory.appending(path: fileName)
        guard isFreeForFound, FileManager.default.fileExists(atPath: file.path) else { return false }
        let kind = FoundMedia.Kind(rawValue: kindRaw) ?? .image
        let recent = Self.chatMessages(in: context).suffix(60).filter { $0.foundKindRaw != nil }.map(\.text)
        var line = FoundMediaLines.pick(avoiding: recent, random: Int.random(in: 0..<10_000), fromHim: fromHim)
        if await engine.isWarm, isFreeForFound {
            isGenerating = true
            await yieldToHim()
            await upkeepTask?.value
            let tokens = await engine.contextTokens
            let prompt = basePrompt(context: context, tokens: tokens, instruction: FoundMediaLines.instruction(kind: kind, fromHim: fromHim))
            if let written = try? await engine.complete(prompt, maxTokens: 40), let clean = ImagePrompt.cleanCaption(written) {
                line = clean
            }
            isGenerating = false
        }
        // Deleted from the gallery while she was writing her line: post nothing.
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        let message = ChatMessage(role: .assistant, text: line, createdAt: Date())
        message.foundKindRaw = kindRaw
        message.foundFileName = fileName
        message.foundSourceURL = source
        message.foundHasAudio = hasAudio
        context.insert(message)
        try? context.save()
        return true
    }
}

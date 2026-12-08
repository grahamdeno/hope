import Foundation
import CoreML
import CoreGraphics
import StableDiffusion
import HopeCore

/// Renders images on the device with Core ML Stable Diffusion. Loaded only while it renders;
/// the chat model is unloaded first, and this is unloaded before the chat model loads again.
actor ImageEngine {
    static let shared = ImageEngine()

    /// Where Core ML runs the model. The CI smoke test can change it to compare; the app never does.
    nonisolated(unsafe) static var computeUnits: MLComputeUnits = .cpuAndNeuralEngine

    /// Whether a render is running, readable without waiting on the engine (a model load can't be
    /// interrupted, and everything that asks the engine for anything waits behind it).
    nonisolated let activity = EngineActivity()

    private var pipeline: (any StableDiffusionPipelineProtocol)?
    private var loadedKind: ImageModelSpec.Kind?
    /// Each shape (square, portrait, landscape) is its own folder and its own loaded pipeline.
    private var loadedFolder: URL?

    enum ImageError: LocalizedError {
        case notInstalled, noImage
        var errorDescription: String? {
            switch self {
            case .notInstalled: "The image model is not installed."
            case .noImage: "The image did not come out."
            }
        }
    }

    /// One queue for every load and unload. Release picture model unloads here, and the next
    /// refresh loads here afterwards, so the two never run on the thread that is waiting for them
    /// (that reload is what held the model again and never finished).
    private static let pipelineQueue = DispatchQueue(label: "com.grahamdeno.hope.image-pipeline", qos: .userInitiated)
    /// True while this actor has handed the pipeline to `pipelineQueue`.
    private var pipelineBusy = false

    /// How many renders have started, so a delayed unload knows whether the model was used again.
    private var renders = 0
    /// Bumped by Release picture model so a keep-alive timer from the stopped picture can't unload
    /// the pipeline a refresh just loaded.
    private var keepToken = 0
    static let keepAfterStop: Duration = .seconds(60)

    private func claimPipeline() async throws {
        while pipelineBusy {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(40))
        }
        pipelineBusy = true
    }

    /// After a stopped picture: unload in a minute unless another render started or Release ran.
    private func unloadSoonIfUnused() {
        let mark = renders
        let token = keepToken
        Task { [weak self] in
            try? await Task.sleep(for: Self.keepAfterStop)
            await self?.unloadIfUnused(since: mark, token: token)
        }
    }

    private func unloadIfUnused(since mark: Int, token: Int) async {
        guard token == keepToken, renders == mark, !activity.isBusy, !pipelineBusy else { return }
        await unload()
    }

    /// Drops a keep-alive timer scheduled by a picture Release just stopped.
    func invalidateKeeps() { keepToken &+= 1 }

    func unload() async {
        // A draw still inside the queue owns the pipeline and drops it when it returns.
        guard !pipelineBusy else { return }
        pipelineBusy = true
        defer { pipelineBusy = false }
        let previous = pipeline
        pipeline = nil
        loadedKind = nil
        loadedFolder = nil
        guard let previous else { return }
        activity.beginUnload()
        defer { activity.endUnload() }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Self.pipelineQueue.async {
                previous.unloadResources()
                continuation.resume()
            }
        }
    }

    /// Confirms the picture folder opens, and drops a pipeline already in memory. It does not load
    /// the Core ML models. With reduced memory, `loadResources` loads each UNet chunk and unloads it
    /// at once. That abandoned Neural Engine compile is a new `weights1.bin` in Library/Caches, and
    /// the next picture writes another. A picture loads the chunk and holds it for the draw, which
    /// is long enough for that specialized copy to be the one later pictures reuse.
    func warmUp(spec: ImageModelSpec, folder: URL) async throws {
        await VoiceGate.shared.beginHeavy("warming up the photo model", releaseVoiceModel: true)
        defer { VoiceGate.shared.endHeavy() }
        try await claimPipeline()
        defer { pipelineBusy = false }
        activity.begin(owner: nil, label: "warming up the photo model")
        defer { activity.end() }
        if Task.isCancelled { return }
        let previous = pipeline
        pipeline = nil
        loadedKind = nil
        loadedFolder = nil
        let units = Self.computeUnits
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            Self.pipelineQueue.async {
                do {
                    previous?.unloadResources()
                    _ = try Self.makePipeline(kind: spec.kind, folder: folder, computeUnits: units)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Renders one image. `progress` gets 0...1; cancelling the task stops it. `latentsFinite` (CI only)
    /// hears after each step whether the latents are free of NaN and infinity.
    ///
    /// The load, the draw and the unload run on `pipelineQueue`, off the thread that is awaiting
    /// them. Release picture model unloads on that same queue and only then returns, so a refresh
    /// loads after the unload has finished instead of taking the model and never coming back.
    func render(
        spec: ImageModelSpec,
        folder: URL,
        prompt: String,
        negative: String,
        seed: UInt32,
        reference: CGImage? = nil,
        strength: Float = LookReference.loosest,
        progress: @escaping @Sendable (Double) -> Void,
        latentsFinite: (@Sendable (Bool) -> Void)? = nil,
        keepLoaded: Bool = false,
        owner: UUID? = nil,
        label: String = "an earlier picture",
        attempt: Int? = nil,
        faceDetail: Bool = false,
        handDetail: Bool = false,
        detailProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> CGImage {
        // Never beside her voice: wait while speech is being made, and let the voice model go first.
        await VoiceGate.shared.beginHeavy(label, releaseVoiceModel: true)
        defer { VoiceGate.shared.endHeavy() }
        if pipelineBusy { EngineLog.add("\(label) waits for the engine to be free" + EngineLog.tag(owner, attempt)) }
        try await claimPipeline()
        defer { pipelineBusy = false }
        activity.begin(owner: owner, label: label, attempt: attempt)
        if pipeline != nil, loadedKind == spec.kind, loadedFolder == folder {
            EngineLog.add("reusing the photo model already in memory")
        }
        defer { activity.end() }
        try Task.checkCancellation()
        renders += 1
        let stop = StopBox()
        let lettingGo = activity
        let existing = pipeline
        let existingKind = loadedKind
        let existingFolder = loadedFolder
        let units = Self.computeUnits
        // Which prepared copies this folder makes, so the cache cleanup keeps them (SpecializationRecord).
        let specializedBefore = SpecializationRecord.snapshot()
        let drawStarted = Date()
        let firstStep = FirstStepClock()
        let timedProgress: @Sendable (Double) -> Void = { fraction in
            firstStep.mark()
            progress(fraction)
        }
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<DrawOutcome, Never>) in
                Self.pipelineQueue.async {
                    let value = Self.draw(
                        existing: existing, existingKind: existingKind, existingFolder: existingFolder,
                        spec: spec, folder: folder, prompt: prompt, negative: negative, seed: seed,
                        reference: reference, strength: strength, keepLoaded: keepLoaded, computeUnits: units,
                        stop: stop, lettingGo: { lettingGo.isLettingGo }, progress: timedProgress, latentsFinite: latentsFinite,
                        faceDetail: faceDetail, handDetail: handDetail, detailProgress: detailProgress
                    )
                    continuation.resume(returning: value)
                }
            }
        } onCancel: {
            stop.stop()
        }
        let freshCopies = SpecializationRecord.record(folder: folder, before: specializedBefore)
        if !outcome.cancelled, outcome.error == nil, outcome.image != nil {
            SpecializationRecord.markPrepared(folder: folder)
            // The model guide's "first photo works" check.
            ModelProof.mark(.photoDrew, spec.kind.rawValue)
        }
        EngineLog.add(PhotoLoadReport.line(
            readySeconds: firstStep.firstStep.map { $0.timeIntervalSince(drawStarted) },
            totalSeconds: Date().timeIntervalSince(drawStarted),
            freshCopies: freshCopies,
            reusedLoaded: existing != nil && existingKind == spec.kind && existingFolder == folder,
            outcome: outcome.cancelled ? .stopped : (outcome.error != nil || outcome.image == nil) ? .failed : .done
        ))
        pipeline = outcome.pipeline
        loadedKind = outcome.pipeline == nil ? nil : spec.kind
        loadedFolder = outcome.pipeline == nil ? nil : folder
        // Stopped while the model loaded (that part can't be interrupted): return at once, but keep
        // what was loaded for a short while (build 33). A Retry of the same photo then starts drawing
        // straight away instead of paying for the whole load again. Release picture model cancels
        // that timer and unloads. Unused, it is unloaded after a minute.
        if outcome.cancelled {
            unloadSoonIfUnused()
            throw CancellationError()
        }
        if let error = outcome.error { throw error }
        guard let image = outcome.image else { throw ImageError.noImage }
        return image
    }

    private nonisolated static func makePipeline(kind: ImageModelSpec.Kind, folder: URL, computeUnits: MLComputeUnits) throws -> any StableDiffusionPipelineProtocol {
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        switch kind {
        case .sd15:
            return try StableDiffusionPipeline(
                resourcesAt: folder,
                controlNet: [],
                configuration: config,
                disableSafety: true,
                reduceMemory: true
            )
        case .sdxl, .wai17, .privateModel, .character:
            return try StableDiffusionXLPipeline(resourcesAt: folder, configuration: config, reduceMemory: true)
        }
    }

    /// Runs on `pipelineQueue`. Does not touch the actor. A stopped load keeps the pipeline so the
    /// caller can reuse it; a finished picture unloads it unless a GIF still needs it.
    private nonisolated static func draw(
        existing: (any StableDiffusionPipelineProtocol)?,
        existingKind: ImageModelSpec.Kind?,
        existingFolder: URL?,
        spec: ImageModelSpec,
        folder: URL,
        prompt: String,
        negative: String,
        seed: UInt32,
        reference: CGImage?,
        strength: Float,
        keepLoaded: Bool,
        computeUnits: MLComputeUnits,
        stop: StopBox,
        lettingGo: @escaping @Sendable () -> Bool,
        progress: @escaping @Sendable (Double) -> Void,
        latentsFinite: (@Sendable (Bool) -> Void)?,
        faceDetail: Bool = false,
        handDetail: Bool = false,
        detailProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) -> DrawOutcome {
        let pipeline: any StableDiffusionPipelineProtocol
        do {
            if let existing, existingKind == spec.kind, existingFolder == folder {
                pipeline = existing
            } else {
                existing?.unloadResources()
                let made = try makePipeline(kind: spec.kind, folder: folder, computeUnits: computeUnits)
                // Not loadResources(). With reduced memory that prewarms each UNet chunk and drops
                // it before the draw, and Core ML leaves another weights1.bin in Caches. The draw
                // loads each model when it needs it and holds the UNet until the steps finish.
                pipeline = made
            }
        } catch {
            return DrawOutcome(image: nil, pipeline: nil, cancelled: false, error: error)
        }
        if stop.isStopped || lettingGo() {
            return DrawOutcome(image: nil, pipeline: pipeline, cancelled: true, error: nil)
        }
        var config = PipelineConfiguration(prompt: prompt)
        config.negativePrompt = negative
        config.seed = seed
        config.stepCount = spec.stepCount
        config.guidanceScale = spec.guidanceScale
        config.schedulerType = .dpmSolverMultistepScheduler
        if spec.karras { config.schedulerTimestepSpacing = .karras }
        config.disableSafety = true
        if let reference, spec.supportsReference {
            // Her look from a photo: image-to-image from the reference, same saved seed.
            config.startingImage = reference
            config.strength = strength
        }
        if spec.isXL {
            config.encoderScaleFactor = spec.latentScale
            config.decoderScaleFactor = spec.latentScale
            config.originalSize = Float32(spec.imageSize)
            config.targetSize = Float32(spec.imageSize)
        }
        do {
            let images = try pipeline.generateImages(configuration: config) { step in
                progress(Double(step.step + 1) / Double(max(step.stepCount, 1)))
                // Only the CI check asks for this (it reads every latent value).
                if let latentsFinite {
                    latentsFinite(step.currentLatentSamples.allSatisfy { $0.scalars.allSatisfy(\.isFinite) })
                }
                return !stop.isStopped && !lettingGo()
            }
            if stop.isStopped || lettingGo() {
                return DrawOutcome(image: nil, pipeline: pipeline, cancelled: true, error: nil)
            }
            guard var image = images.compactMap({ $0 }).first else {
                if !keepLoaded { pipeline.unloadResources() }
                return DrawOutcome(image: nil, pipeline: keepLoaded ? pipeline : nil, cancelled: false, error: ImageError.noImage)
            }
            // The face and hand detail passes, with the pipeline still in hand: no second model, no new load.
            if spec.supportsReference {
                var passes: [FaceDetailPass.Target] = []
                if faceDetail { passes.append(.face) }
                if handDetail { passes.append(.hand) }
                for target in passes {
                    let refined = refine(target, in: image, pipeline: pipeline, base: config, stop: stop, lettingGo: lettingGo,
                                         character: spec.kind == .character, detailProgress: detailProgress)
                    if refined.cancelled {
                        return DrawOutcome(image: nil, pipeline: pipeline, cancelled: true, error: nil)
                    }
                    image = refined.image
                }
            }
            if !keepLoaded { pipeline.unloadResources() }
            return DrawOutcome(image: image, pipeline: keepLoaded ? pipeline : nil, cancelled: false, error: nil)
        } catch {
            if !keepLoaded { pipeline.unloadResources() }
            return DrawOutcome(image: nil, pipeline: keepLoaded ? pipeline : nil, cancelled: false, error: error)
        }
    }

    /// The face and hand detail passes (Graham's go, 2026-12-04). Runs on `pipelineQueue` right after
    /// the draw, with the same pipeline, prompt, negative and seed: the crop, enlarged to the
    /// picture's size, is redrawn image-to-image at `FaceDetail.strength` and pasted back. Any failure
    /// keeps the picture as it was; only a stop is passed on.
    private nonisolated static func refine(
        _ target: FaceDetailPass.Target,
        in image: CGImage,
        pipeline: any StableDiffusionPipelineProtocol,
        base: PipelineConfiguration,
        stop: StopBox,
        lettingGo: @escaping @Sendable () -> Bool,
        character: Bool = false,
        detailProgress: (@Sendable (Int, Int) -> Void)?
    ) -> (image: CGImage, cancelled: Bool) {
        if stop.isStopped || lettingGo() { return (image, true) }
        let name = target.rawValue
        guard let region = FaceDetailPass.region(target, in: image) else {
            EngineLog.add("\(name) detail: nothing to refine (none found, or already drawn large)")
            return (image, false)
        }
        guard let start = FaceDetailPass.enlarged(image, crop: region.crop) else {
            EngineLog.add("\(name) detail: couldn't cut out the crop; picture kept as it was")
            return (image, false)
        }
        EngineLog.add("\(name) detail: refining a \(Int(region.crop.width)) x \(Int(region.crop.height)) crop (\(region.found))")
        var config = base
        config.startingImage = start
        config.strength = FaceDetail.strength(face: target == .face, character: character)
        let began = Date()
        do {
            let images = try pipeline.generateImages(configuration: config) { step in
                detailProgress?(step.step + 1, max(step.stepCount, 1))
                return !stop.isStopped && !lettingGo()
            }
            if stop.isStopped || lettingGo() { return (image, true) }
            guard let redrawn = images.compactMap({ $0 }).first,
                  let pasted = FaceDetailPass.paste(redrawn, into: image, crop: region.crop) else {
                EngineLog.add("\(name) detail: no redraw came back; picture kept as it was")
                return (image, false)
            }
            EngineLog.add("\(name) detail: done in \(Int(Date().timeIntervalSince(began)))s")
            return (pasted, false)
        } catch {
            EngineLog.add("\(name) detail: failed (\(error.localizedDescription)); picture kept as it was")
            return (image, false)
        }
    }
}

/// The picture a queue draw came back with. The pipeline is nil when it was unloaded.
private struct DrawOutcome: @unchecked Sendable {
    var image: CGImage?
    var pipeline: (any StableDiffusionPipelineProtocol)?
    var cancelled: Bool
    var error: Error?
}

/// Set when the render task is cancelled. Read from the pipeline queue, which is not that task.
private final class StopBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func stop() { lock.withLock { stopped = true } }
    var isStopped: Bool { lock.withLock { stopped } }
}

/// Lock-protected render state of the image engine.
final class EngineActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var current: PictureEngineHolder?

    /// When the engine began unloading the model (not a picture, but it holds the engine too).
    private var unloading: Date?

    /// Build 33: who has the engine and what it is, so a picture waiting for it can say so.
    /// `attempt` is the chat photo's try, so a retry can tell its own new try from an older load.
    func begin(owner: UUID? = nil, label: String = "an earlier picture", attempt: Int? = nil) {
        lock.withLock { current = PictureEngineHolder(owner: owner, label: label, attempt: attempt) }
        EngineLog.add("engine starts \(label)" + EngineLog.tag(owner, attempt))
    }
    func end() {
        let ended = lock.withLock { () -> PictureEngineHolder? in
            let was = current
            current = nil
            return was
        }
        if let ended {
            let seconds = Int(Date().timeIntervalSince(ended.since))
            EngineLog.add("engine done with \(ended.label)" + EngineLog.tag(ended.owner, ended.attempt)
                          + " after \(seconds)s" + (ended.abandoned ? ", it had been stopped" : ""))
        }
    }
    /// A stopped picture whose model load is still finishing.
    func abandon() {
        let label = lock.withLock { () -> String? in
            guard current != nil, current?.abandoned == false else { return nil }
            current?.abandoned = true
            return current?.label
        }
        if let label { EngineLog.add("stopped \(label); its model call finishes first (it can't be interrupted)") }
    }
    func beginUnload() {
        lock.withLock { unloading = Date() }
        EngineLog.add("engine unloads the photo model")
    }
    func endUnload() { lock.withLock { unloading = nil } }
    var holder: PictureEngineHolder? { lock.withLock { current } }
    var busySince: Date? { lock.withLock { current?.since ?? unloading } }
    var isLettingGo: Bool { lock.withLock { current?.abandoned == true } }
    var isBusy: Bool { lock.withLock { current != nil } }
    var isUnloading: Bool { lock.withLock { unloading != nil } }

    /// One line for the Jobs screen, or nil when the engine is free.
    func statusLine(now: Date = Date()) -> String? {
        let (held, unloadSince) = lock.withLock { (current, unloading) }
        func clock(_ since: Date) -> String {
            let s = max(0, Int(now.timeIntervalSince(since)))
            return String(format: "%d:%02d", s / 60, s % 60)
        }
        if let held {
            if held.abandoned {
                return "Finishing a model call for \(held.label) that was stopped (\(clock(held.since))). A load can't be stopped part-way; a retry of that photo picks it up."
            }
            return "Working on \(held.label) (\(clock(held.since)))."
        }
        if let unloadSince { return "Unloading (\(clock(unloadSince)))." }
        return nil
    }
}

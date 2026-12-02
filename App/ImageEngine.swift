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

    private func load(kind: ImageModelSpec.Kind, folder: URL) throws -> any StableDiffusionPipelineProtocol {
        if let pipeline, loadedKind == kind, loadedFolder == folder { return pipeline }
        unload()
        let config = MLModelConfiguration()
        config.computeUnits = Self.computeUnits
        let made: any StableDiffusionPipelineProtocol
        switch kind {
        case .sd15:
            made = try StableDiffusionPipeline(
                resourcesAt: folder,
                controlNet: [],
                configuration: config,
                disableSafety: true,
                reduceMemory: true
            )
        case .sdxl, .wai17, .privateModel, .character:
            made = try StableDiffusionXLPipeline(resourcesAt: folder, configuration: config, reduceMemory: true)
        }
        try made.loadResources()
        pipeline = made
        loadedKind = kind
        loadedFolder = folder
        return made
    }

    func unload() {
        pipeline?.unloadResources()
        pipeline = nil
        loadedKind = nil
        loadedFolder = nil
    }

    /// Loads the pipeline once, then unloads it. The model is not left in memory: `render` unloads
    /// after every picture unless `keepLoaded` is set, and this does the same. The first load is what
    /// specializes the compiled model for this phone; that specialized copy stays on disk.
    func warmUp(spec: ImageModelSpec, folder: URL) throws {
        activity.begin()
        defer { activity.end() }
        if Task.isCancelled { return }
        _ = try load(kind: spec.kind, folder: folder)
        unload()
    }

    /// Renders one image. `progress` gets 0...1; cancelling the task stops it. `latentsFinite` (CI only)
    /// hears after each step whether the latents are free of NaN and infinity.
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
        keepLoaded: Bool = false
    ) throws -> CGImage {
        activity.begin()
        defer { activity.end() }
        try Task.checkCancellation()
        let pipeline = try load(kind: spec.kind, folder: folder)
        // Stopped while the model loaded (that part can't be interrupted): let it go at once.
        if Task.isCancelled { unload(); throw CancellationError() }
        // A run of frames (a GIF) keeps the model loaded between them; the caller unloads it after.
        defer { if !keepLoaded || Task.isCancelled { unload() } }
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
        let images = try pipeline.generateImages(configuration: config) { step in
            progress(Double(step.step + 1) / Double(max(step.stepCount, 1)))
            // Only the CI check asks for this (it reads every latent value).
            if let latentsFinite {
                latentsFinite(step.currentLatentSamples.allSatisfy { $0.scalars.allSatisfy(\.isFinite) })
            }
            return !Task.isCancelled
        }
        guard let image = images.compactMap({ $0 }).first else { throw ImageError.noImage }
        return image
    }
}

/// Lock-protected render state of the image engine.
final class EngineActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var since: Date?
    private var stopped = false

    func begin() { lock.withLock { since = Date(); stopped = false } }
    func end() { lock.withLock { since = nil; stopped = false } }
    /// A stopped picture whose model load is still finishing.
    func abandon() { lock.withLock { if since != nil { stopped = true } } }
    var busySince: Date? { lock.withLock { since } }
    var isLettingGo: Bool { lock.withLock { since != nil && stopped } }
}

import CoreGraphics
import CoreML
import Foundation
import Observation
import StableDiffusion
import UIKit
import HopeCore

/// The optional AI video model for GIFs (build 19, his request): AnimateDiff-Lightning on SD 1.5,
/// converted to Core ML (16 frames, 384x512). Downloaded only when he taps Download in Settings or
/// the GIF maker, from his private `video-v3` release, checked file by file and compiled on the
/// phone. It runs only on this phone, with the chat and picture models unloaded first.
@MainActor
@Observable
final class VideoMotionModel {
    static let shared = VideoMotionModel()
    static let frameDelay = VideoMotion.frameDelay

    enum State: Equatable {
        case unsupported(String)
        case missing
        case working(String, Double)
        case ready
        case failed(String)
    }

    private(set) var state: State = .missing
    private var task: Task<Void, Never>?

    nonisolated static var folder: URL { Storage.directory.appending(path: "Models/Video", directoryHint: .isDirectory) }
    nonisolated static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: PrivateModelInstall.readyMarker).path)
    }

    /// Measured need (see STATUS): weights about 1 GB plus the 16-frame activations; phones with
    /// less than 12 GB can't give one app that much.
    nonisolated static var unsupportedReason: String? {
        ProcessInfo.processInfo.physicalMemory < 11_000_000_000
            ? "It needs an iPhone with 12 GB of memory (iPhone 17 Pro or newer)." : nil
    }

    init() { refresh() }

    func refresh() {
        guard task == nil else { return }
        if let reason = Self.unsupportedReason { state = .unsupported(reason); return }
        if case .failed = state, !Self.isInstalled { return }
        state = Self.isInstalled ? .ready : .missing
    }

    var isReady: Bool { state == .ready }
    var isWorking: Bool { task != nil }

    var statusText: String {
        switch state {
        case .unsupported(let reason): "AI video can't run on this phone. \(reason)"
        case .missing: "AI video needs a one-time download of about 1.6 GB (her Info page > What she makes > GIF motion, or Download below). Each GIF takes a few minutes."
        case .working(let what, let fraction): "\(what) \(Int(fraction * 100))%"
        case .ready: "Ready. A 16-frame clip takes a few minutes; the chat waits while it draws."
        case .failed(let reason): "The download didn't finish: \(reason)"
        }
    }

    var shortStatus: String {
        switch state {
        case .unsupported: "not on this phone"
        case .missing: "not downloaded"
        case .working: "downloading"
        case .ready: "ready"
        case .failed: "download failed"
        }
    }

    // MARK: Download (only when he asks)

    func download() {
        guard task == nil, Self.unsupportedReason == nil, !Self.isInstalled else { return }
        ModelsTokenSeed.seedKeychainIfNeeded()
        guard let token = PrivateModelToken.read() else {
            state = .failed("The private model token is missing from this build.")
            return
        }
        state = .working("Starting…", 0)
        task = Task { [weak self] in
            await self?.install(token: token)
            self?.task = nil
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func install(token: String) async {
        let installer = PrivateModelInstaller(repo: PrivateReleases.repo, token: token)
        let background = UIApplication.shared.beginBackgroundTask(withName: "video-model") {}
        defer { UIApplication.shared.endBackgroundTask(background) }
        do {
            let assets = try await installer.assets(tag: VideoMotion.tag)
            let manifest = try await installer.json(VideoMotion.Manifest.self, asset: VideoMotion.manifestAsset, in: assets)
            if let problem = manifest.problems.first { throw VideoProblem("The video model's list is wrong (\(problem)).") }
            let root = Self.folder.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            Storage.protectModel(root)
            let staging = root.appending(path: "staging-video", directoryHint: .isDirectory)
            let building = root.appending(path: "building-video", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: building)
            try FileManager.default.createDirectory(at: building, withIntermediateDirectories: true)
            guard PrivateModelInstaller.freeSpace >= manifest.totalBytes * 2 + (1 << 30) else {
                throw ShapeSpaceError(need: manifest.totalBytes * 2 + (1 << 30))
            }
            let total = Double(max(1, manifest.totalBytes))
            var done: Int64 = 0
            for (index, file) in manifest.files.enumerated() {
                try Task.checkCancellation()
                let base = done
                let label = "Downloading the video model (file \(index + 1) of \(manifest.files.count))…"
                state = .working(label, Double(base) / total)
                let target = (file.path.contains(".mlpackage/") ? staging : building).appending(path: file.path)
                try await installer.fetch(file, assets: assets, to: target) { [weak self] written in
                    Task { @MainActor [weak self] in self?.state = .working(label, Double(base + written) / total) }
                }
                done += file.size
            }
            for (index, package) in manifest.packages.enumerated() {
                try Task.checkCancellation()
                state = .working("Preparing the video model for this phone (\(index + 1) of \(manifest.packages.count))…", 1)
                try await PrivateModelInstaller.compile(package: package, in: staging, to: building)
            }
            try? FileManager.default.removeItem(at: staging)
            try Data().write(to: building.appending(path: PrivateModelInstall.readyMarker))
            try? FileManager.default.removeItem(at: Self.folder)
            try FileManager.default.moveItem(at: building, to: Self.folder)
            Storage.protectModel(Self.folder)
            state = .ready
        } catch is CancellationError {
            state = .missing
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    struct VideoProblem: LocalizedError {
        var text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    // MARK: Drawing

    /// 16 frames of his picture moving. Call through ChatController.exclusiveVideoWork so the chat
    /// and picture models are unloaded first. Cancelling stops between model calls.
    func render(source: CGImage, description: String, seed: UInt64 = UInt64.random(in: 1...UInt64.max),
                gate: VideoPipeline.Gate? = nil,
                progress: @escaping @Sendable (Double) -> Void) async throws -> [CGImage] {
        guard isReady else { throw VideoProblem("The AI video model isn't downloaded yet.") }
        guard let prompt = VideoMotion.prompt(description: description) else {
            throw VideoProblem("She can't make that. Everyone has to be an adult.")
        }
        guard let picture = GIFMotionRender.rgba(source, width: VideoMotion.width, height: VideoMotion.height) else {
            throw VideoProblem("The picture couldn't be read.")
        }
        let folder = Self.folder
        let work = Task.detached(priority: .userInitiated) {
            try await VideoPipeline(folder: folder).run(picture: picture, prompt: prompt, seed: seed, gate: gate, progress: progress)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}


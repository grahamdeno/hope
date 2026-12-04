import CoreGraphics
import CoreML
import Foundation
import Observation
import UIKit
import HopeCore

/// The photo upscaler's download (Graham's go, 2026-12-04): about 9 MB from his private
/// `upscaler-v1` release, checked file by file and compiled on the phone, the same path as the
/// video model and shape packs. Fetched once on its own when the photo model is ready, or from
/// Settings > Photos. Drawing is `UpscaleRun`.
@MainActor
@Observable
final class UpscalerModel {
    static let shared = UpscalerModel()

    enum State: Equatable {
        case missing
        case working(String, Double)
        case ready
        case failed(String)
    }

    private(set) var state: State = .missing
    private var task: Task<Void, Never>?

    nonisolated static var folder: URL { Storage.directory.appending(path: "Models/Upscaler", directoryHint: .isDirectory) }
    nonisolated static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: PrivateModelInstall.readyMarker).path)
    }
    /// Settings > Photos > Sharper photos (on by default once downloaded).
    nonisolated static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "photoUpscale") as? Bool ?? true
    }

    init() { refresh() }

    func refresh() {
        guard task == nil else { return }
        if case .failed = state, !Self.isInstalled { return }
        state = Self.isInstalled ? .ready : .missing
    }

    var isWorking: Bool { task != nil }

    var statusText: String {
        switch state {
        case .missing: "Not downloaded (about 9 MB)."
        case .working(let what, let fraction): "\(what) \(Int(fraction * 100))%"
        case .ready: "Ready."
        case .failed(let reason): "The download didn't finish: \(reason)"
        }
    }

    /// Once, on its own, after the photo model is ready (a failure tries again next launch).
    func downloadOnceIfNeeded() {
        let key = "upscalerTried.\(Upscale.tag)"
        guard !Self.isInstalled, task == nil, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        download()
    }

    func download() {
        guard task == nil, !Self.isInstalled else { return }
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

    private func install(token: String) async {
        let installer = PrivateModelInstaller(repo: PrivateReleases.repo, token: token)
        let background = UIApplication.shared.beginBackgroundTask(withName: "upscaler-model") {}
        defer { UIApplication.shared.endBackgroundTask(background) }
        do {
            let assets = try await installer.assets(tag: Upscale.tag)
            let manifest = try await installer.json(Upscale.Manifest.self, asset: Upscale.manifestAsset, in: assets)
            if let problem = manifest.problems.first { throw UpscaleRun.Failure(text: "The upscaler's list is wrong (\(problem)).") }
            let root = Self.folder.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            Storage.protectModel(root)
            let staging = root.appending(path: "staging-upscaler", directoryHint: .isDirectory)
            let building = root.appending(path: "building-upscaler", directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: staging)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: building)
            try FileManager.default.createDirectory(at: building, withIntermediateDirectories: true)
            let total = Double(max(1, manifest.totalBytes))
            var done: Int64 = 0
            for file in manifest.files {
                try Task.checkCancellation()
                let base = done
                state = .working("Downloading the upscaler…", Double(base) / total)
                let target = (file.path.contains(".mlpackage/") ? staging : building).appending(path: file.path)
                try await installer.fetch(file, assets: assets, to: target) { [weak self] written in
                    Task { @MainActor [weak self] in self?.state = .working("Downloading the upscaler…", Double(base + written) / total) }
                }
                done += file.size
            }
            state = .working("Preparing the upscaler for this phone…", 1)
            try await PrivateModelInstaller.compile(package: Upscale.package, in: staging, to: building)
            try? FileManager.default.removeItem(at: staging)
            try Data().write(to: building.appending(path: PrivateModelInstall.readyMarker))
            try? FileManager.default.removeItem(at: Self.folder)
            try FileManager.default.moveItem(at: building, to: Self.folder)
            Storage.protectModel(Self.folder)
            state = .ready
        } catch is CancellationError {
            state = .missing
        } catch {
            UserDefaults.standard.removeObject(forKey: "upscalerTried.\(Upscale.tag)")
            state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// The finished photo at twice its size, or the photo as drawn when the upscaler is off, not
    /// downloaded, the phone is hot, or anything fails. Runs off the main thread.
    nonisolated static func sharpen(_ image: CGImage, shouldStop: @escaping @Sendable () -> Bool = { false },
                                    progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> CGImage {
        guard isEnabled, isInstalled else { return image }
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical {
            EngineLog.add("upscaler skipped: the phone is hot")
            return image
        }
        let folder = Self.folder
        let began = Date()
        let box = ImageBox(image)
        let result = await Task.detached(priority: .userInitiated) { () -> ImageBox? in
            do {
                return ImageBox(try UpscaleRun.upscale(box.image, model: folder, shouldStop: shouldStop, progress: progress))
            } catch {
                EngineLog.add("upscaler: \((error as? LocalizedError)?.errorDescription ?? "\(error)"); photo kept as drawn")
                return nil
            }
        }.value
        guard let result else { return image }
        EngineLog.add("upscaler: \(image.width) x \(image.height) to \(result.image.width) x \(result.image.height) in \(Int(Date().timeIntervalSince(began)))s")
        return result.image
    }
}

/// A CGImage handed across tasks (CGImage is immutable).
private final class ImageBox: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

/// Set when the picture's task is cancelled; read between upscaler tiles on another thread.
final class UpscaleStop: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func stop() { lock.withLock { stopped = true } }
    var isStopped: Bool { lock.withLock { stopped } }
}

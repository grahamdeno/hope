import Foundation
import Observation
import UIKit
import CryptoKit
import LocalLLMClientUtility
import HopeCore

/// Owns the model file: the one-time download from Hugging Face, the check, Files import and
/// replacement. This is the only part of the app that uses the network, and only until the
/// file has been checked.
@MainActor
@Observable
final class ModelStore {
    enum State: Equatable {
        case missing
        case downloading(Double)
        case checking
        case ready
        case failed(String)
    }

    private(set) var state: State = .missing
    /// The image model, downloaded right after the chat model.
    private(set) var imageState: State = .missing
    private(set) var imageKind: ImageModelSpec.Kind = .sd15
    let canUseSDXL = ImageModelCatalog.canUseSDXL(physicalMemory: ProcessInfo.processInfo.physicalMemory)
    private var imageTask: Task<Void, Never>?
    private(set) var installed: InstalledModel?
    let recommended: ModelSpec = ModelCatalog.pick(physicalMemory: ProcessInfo.processInfo.physicalMemory)

    private var downloadTask: Task<Void, Never>?

    /// The optional vision model, downloaded the first time he attaches a photo (or from Settings).
    private(set) var visionState: State = .missing
    let visionSpec = VisionCatalog.current
    private var visionTask: Task<Void, Never>?

    struct InstalledModel: Codable, Equatable {
        var fileName: String
        var displayName: String
        var sizeBytes: Int64
        var checkedAt: Date
        var source: String
    }

    /// Application Support/Hope/Models, excluded from backup.
    static var modelsRoot: URL {
        let url = Storage.directory.appending(path: "Models", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        Storage.protectModel(url)
        return url
    }

    private static var markerURL: URL { modelsRoot.appending(path: "installed.json") }
    private static var importedRoot: URL {
        let url = modelsRoot.appending(path: "imported", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    init() {
        ModelsTokenSeed.seedKeychainIfNeeded()
        if !UserDefaults.standard.bool(forKey: "modelProtectionUntilFirstUnlock") {
            Storage.relaxModelProtection(under: Self.modelsRoot)
            UserDefaults.standard.set(true, forKey: "modelProtectionUntilFirstUnlock")
        }
        if let raw = UserDefaults.standard.string(forKey: "imageKind"), let kind = ImageModelSpec.Kind(rawValue: raw) {
            imageKind = kind
        } else if let installedKind = Self.imageMarkerKind() {
            imageKind = installedKind
        } else if canUseSDXL {
            // A fresh install uses the private model. The public photo models are not downloaded.
            imageKind = .privateModel
        }
        if Self.visionInstalled(visionSpec) {
            visionState = .ready
        } else if UserDefaults.standard.bool(forKey: "visionDownloadStarted") {
            startVisionDownload()
        }
        if canUseSDXL, Self.privatePhotoModelReady() {
            adoptPrivatePhotoModel()
        } else if Self.imageMarkerKind() == imageKind {
            imageState = .ready
            // Installs from before "Her look from a photo" lack the small VAE encoder; fetch it quietly.
            // Phones on the private model do not top up a public photo model.
            if !canUseSDXL, !Self.imageFilesPresent(imageSpec) { topUpImageFiles() }
        } else if UserDefaults.standard.bool(forKey: "imageDownloadStarted") {
            startImageDownload()
        }
        if let data = try? Data(contentsOf: Self.markerURL),
           let model = try? JSONDecoder().decode(InstalledModel.self, from: data),
           let url = Self.fileURL(for: model),
           FileManager.default.fileExists(atPath: url.path) {
            installed = model
            state = .ready
            if model.source == "huggingface", let target = ModelCatalog.upgrade(from: model.fileName) {
                startUpgrade(to: target)
            }
        } else if UserDefaults.standard.bool(forKey: "downloadStarted") {
            // A background download may still be running from a previous launch; reattach.
            startDownload()
        }
    }

    var modelURL: URL? {
        installed.flatMap(Self.fileURL(for:))
    }

    private static func downloader(for spec: ModelSpec) -> FileDownloader {
        FileDownloader(
            source: .huggingFace(id: spec.repo, globs: [spec.fileName]),
            destination: modelsRoot,
            configuration: .background(withIdentifier: "com.grahamdeno.hope.model")
        )
    }

    private static func fileURL(for model: InstalledModel) -> URL? {
        if model.source == "files" {
            return importedRoot.appending(path: model.fileName)
        }
        guard let spec = ModelCatalog.spec(forFileName: model.fileName) else { return nil }
        return downloader(for: spec).destination.appending(path: spec.fileName)
    }

    // MARK: Upgrade

    /// Progress of the background swap to the smaller chat model (0...1), nil when none is running.
    private(set) var upgradeProgress: Double?
    private var upgradeTask: Task<Void, Never>?

    /// Downloads the smaller file next to the one in use, checks it, then switches to it and deletes
    /// the old one. The chat keeps working on the old file the whole time; the next load uses the new one.
    private func startUpgrade(to spec: ModelSpec) {
        guard upgradeTask == nil else { return }
        upgradeProgress = 0
        upgradeTask = Task { [weak self] in
            guard let self else { return }
            let downloader = FileDownloader(
                source: .huggingFace(id: spec.repo, globs: [spec.fileName]),
                destination: Self.modelsRoot,
                configuration: .background(withIdentifier: "com.grahamdeno.hope.model.upgrade")
            )
            var attempt = 0
            while !Task.isCancelled {
                do {
                    try await downloader.download { [weak self] fraction in
                        await MainActor.run { self?.upgradeProgress = min(max(fraction, 0), 1) }
                    }
                    break
                } catch {
                    attempt += 1
                    if attempt >= 5 || Task.isCancelled {
                        // The old model keeps working; the next launch tries again.
                        self.upgradeProgress = nil
                        self.upgradeTask = nil
                        return
                    }
                    try? await Task.sleep(for: .seconds(Double(attempt * 5)))
                }
            }
            let file = downloader.destination.appending(path: spec.fileName)
            let result = await Task.detached(priority: .utility) { ModelCheck.verify(file: file, expected: spec) }.value
            defer {
                self.upgradeProgress = nil
                self.upgradeTask = nil
            }
            guard case .success(let size) = result, let old = self.installed, let oldURL = Self.fileURL(for: old) else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            Storage.protectModel(file)
            let model = InstalledModel(fileName: spec.fileName, displayName: spec.displayName, sizeBytes: size,
                                       checkedAt: Date(), source: "huggingface")
            guard let data = try? JSONEncoder().encode(model),
                  (try? data.write(to: Self.markerURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
            else { return }
            self.installed = model
            // A model already in memory keeps its mapping; the file goes once nothing reads it.
            try? FileManager.default.removeItem(at: oldURL)
        }
    }

    // MARK: Download

    func startDownload() {
        guard downloadTask == nil else { return }
        let spec = recommended
        UserDefaults.standard.set(true, forKey: "downloadStarted")
        state = .downloading(0)
        downloadTask = Task { [weak self] in
            await self?.runDownload(spec)
        }
    }

    private func runDownload(_ spec: ModelSpec) async {
        let downloader = Self.downloader(for: spec)
        try? FileManager.default.createDirectory(at: downloader.destination, withIntermediateDirectories: true)
        Storage.protectModel(downloader.destination)
        var attempt = 0
        while !Task.isCancelled {
            do {
                try await downloader.download { [weak self] fraction in
                    await MainActor.run {
                        guard let self, case .downloading = self.state else { return }
                        self.state = .downloading(min(max(fraction, 0), 1))
                    }
                }
                break
            } catch {
                attempt += 1
                if Task.isCancelled { break }
                if attempt >= 5 {
                    state = .failed("The download stopped: \(error.localizedDescription)")
                    downloadTask = nil
                    return
                }
                // Background transfers resume on their own; a hard failure retries here.
                try? await Task.sleep(for: .seconds(Double(attempt * 5)))
            }
        }
        if Task.isCancelled { downloadTask = nil; return }
        let file = downloader.destination.appending(path: spec.fileName)
        await check(file: file, spec: spec, source: "huggingface")
        downloadTask = nil
    }

    private func check(file: URL, spec: ModelSpec?, source: String) async {
        state = .checking
        let result = await Task.detached(priority: .userInitiated) { () -> Result<Int64, ModelCheckError> in
            ModelCheck.verify(file: file, expected: spec)
        }.value
        switch result {
        case .success(let size):
            Storage.protectModel(file)
            let model = InstalledModel(
                fileName: file.lastPathComponent,
                displayName: spec?.displayName ?? file.deletingPathExtension().lastPathComponent,
                sizeBytes: size,
                checkedAt: Date(),
                source: source
            )
            if let data = try? JSONEncoder().encode(model) {
                try? data.write(to: Self.markerURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            UserDefaults.standard.set(false, forKey: "downloadStarted")
            installed = model
            state = .ready
            if imageState != .ready { startImageDownload() }
        case .failure(let error):
            try? FileManager.default.removeItem(at: file)
            state = .failed(error.message)
        }
    }

    // MARK: Files import and replace

    func importFromFiles(_ url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        state = .checking
        let destination = Self.importedRoot.appending(path: url.lastPathComponent)
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            state = .failed("Could not copy the file: \(error.localizedDescription)")
            return
        }
        let previous = installed
        await check(file: destination, spec: ModelCatalog.spec(forFileName: url.lastPathComponent), source: "files")
        if state == .ready, let previous, let current = installed,
           Self.fileURL(for: previous) != Self.fileURL(for: current) {
            remove(previous)
        }
    }

    /// Removes the current model and returns to the download screen.
    func replace() {
        downloadTask?.cancel()
        downloadTask = nil
        if let installed { remove(installed) }
        try? FileManager.default.removeItem(at: Self.markerURL)
        UserDefaults.standard.set(false, forKey: "downloadStarted")
        installed = nil
        state = .missing
    }

    private func remove(_ model: InstalledModel) {
        if let url = Self.fileURL(for: model) {
            try? FileManager.default.removeItem(at: url)
            if model.source != "files" {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appending(path: ".filesmeta"))
            }
        }
    }

    func retry() {
        state = .missing
        startDownload()
    }

    /// True when both models are on the phone.
    var everythingReady: Bool { state == .ready && imageState == .ready }

    // MARK: Image model

    static var imageRoot: URL {
        let url = modelsRoot.appending(path: "Image", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Where the compiled resources for a kind live once checked.
    static func imageFolder(_ kind: ImageModelSpec.Kind) -> URL {
        imageRoot.appending(path: kind.rawValue, directoryHint: .isDirectory)
    }

    var imageSpec: ImageModelSpec { ImageModelCatalog.spec(imageKind) }
    var imageFolder: URL { Self.imageFolder(imageKind) }

    private static var imageMarkerURL: URL { imageRoot.appending(path: "installed.txt") }

    private static func imageMarkerKind() -> ImageModelSpec.Kind? {
        guard let raw = try? String(contentsOf: imageMarkerURL, encoding: .utf8) else { return nil }
        let kind = ImageModelSpec.Kind(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let kind, FileManager.default.fileExists(atPath: imageFolder(kind).path) else { return nil }
        return kind
    }

    /// Switches the image model (Settings). Downloads the other one once, then removes the old one.
    /// Public photo models are not switched to on a phone that uses the private model.
    func useImageModel(_ kind: ImageModelSpec.Kind) {
        guard kind != imageKind || imageState != .ready else { return }
        if canUseSDXL, ImageModelCatalog.retiredFromPhone.contains(kind) { return }
        UserDefaults.standard.set(true, forKey: "imageKindChosen")
        imageFallbackNote = nil
        fallbackKind = nil
        if ImageModelCatalog.spec(kind).isXL && !canUseSDXL { return }
        if kind == .privateModel {
            if Self.privatePhotoModelReady() {
                adoptPrivatePhotoModel()
            } else {
                installPrivateModel()
            }
            return
        }
        imageTask?.cancel()
        imageTask = nil
        imageKind = kind
        UserDefaults.standard.set(kind.rawValue, forKey: "imageKind")
        imageState = .missing
        startImageDownload()
    }

    func retryImage() {
        if canUseSDXL || imageKind == .privateModel || privateInstall != nil {
            installPrivateModel()
            return
        }
        imageState = .missing
        startImageDownload()
    }

    static func imageFilesPresent(_ spec: ImageModelSpec) -> Bool {
        let folder = imageFolder(spec.kind)
        if spec.kind == .privateModel {
            return FileManager.default.fileExists(atPath: folder.appending(path: PrivateModelInstall.readyMarker).path)
        }
        return spec.files.allSatisfy { ImageFileCheck.sizeMatches(folder.appending(path: $0.path), $0) }
    }

    /// True when image-to-image from her reference photo can run with the installed model.
    var canUseReference: Bool {
        imageState == .ready && imageSpec.supportsReference && Self.imageFilesPresent(imageSpec)
    }

    /// Downloads only the files that are missing, without leaving the chat or showing progress.
    private func topUpImageFiles() {
        guard imageTask == nil, imageKind != .privateModel else { return }
        let spec = imageSpec
        imageTask = Task { [weak self] in
            await self?.runImageDownload(spec, quiet: true)
        }
    }

    func startImageDownload() {
        guard imageTask == nil else { return }
        if canUseSDXL {
            if Self.privatePhotoModelReady() {
                adoptPrivatePhotoModel()
                return
            }
            installPrivateModel()
            return
        }
        let spec = imageSpec
        UserDefaults.standard.set(true, forKey: "imageDownloadStarted")
        imageState = .downloading(0)
        imageTask = Task { [weak self] in
            await self?.runImageDownload(spec)
        }
    }

    /// Each file gets its own staging folder: compiled Core ML models repeat file names
    /// (`weight.bin`, `coremldata.bin`), and FileDownloader keys its check by file name.

    /// The model that worked before a background switch, kept on the phone until the new one has
    /// made a photo. Nil when there is none.
    private(set) var fallbackKind: ImageModelSpec.Kind? = UserDefaults.standard.string(forKey: "imageFallbackKind")
        .flatMap(ImageModelSpec.Kind.init(rawValue:)) {
        didSet { UserDefaults.standard.set(fallbackKind?.rawValue, forKey: "imageFallbackKind") }
    }
    /// Shown in Settings after the photo model was switched back because it failed.
    private(set) var imageFallbackNote: String? = UserDefaults.standard.string(forKey: "imageFallbackNote") {
        didSet { UserDefaults.standard.set(imageFallbackNote, forKey: "imageFallbackNote") }
    }
    private var consecutiveImageFailures = 0

    /// A photo came out: the new model works, so the old one is no longer needed.
    func imageRenderSucceeded() {
        consecutiveImageFailures = 0
        guard let old = fallbackKind, old != imageKind else { fallbackKind = nil; return }
        try? FileManager.default.removeItem(at: Self.imageFolder(old))
        fallbackKind = nil
    }

    /// A photo failed (an error or a model that never started). Returns true when the photo model
    /// was switched back to the previous one that worked, so the photo can be tried again at once.
    /// A phone on the private model does not download a public photo model as a fallback.
    func imageRenderFailed(_ reason: String) -> Bool {
        consecutiveImageFailures += 1
        if let old = fallbackKind, old != imageKind, Self.imageFilesPresent(ImageModelCatalog.spec(old)),
           !(canUseSDXL && ImageModelCatalog.retiredFromPhone.contains(old)) {
            let failed = imageKind
            imageKind = old
            UserDefaults.standard.set(old.rawValue, forKey: "imageKind")
            try? old.rawValue.write(to: Self.imageMarkerURL, atomically: true, encoding: .utf8)
            Storage.protectModel(Self.imageMarkerURL)
            fallbackKind = nil
            try? FileManager.default.removeItem(at: Self.imageFolder(failed))
            imageFallbackNote = "\(ImageModelCatalog.spec(failed).displayName) didn't work on this phone (\(reason)), so photos are back on \(ImageModelCatalog.spec(old).displayName)."
            imageState = .ready
            consecutiveImageFailures = 0
            return true
        }
        return false
    }

    private func runImageDownload(_ spec: ImageModelSpec, quiet: Bool = false) async {
        var fetched: [ImageModelFile] = []
        let final = Self.imageFolder(spec.kind)
        let staging = Self.imageRoot.appending(path: "staging-\(spec.kind.rawValue)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: final, withIntermediateDirectories: true)
        Storage.protectModel(final)
        let total = Double(spec.sizeBytes)
        var done: Int64 = 0
        for (index, file) in spec.files.enumerated() {
            if Task.isCancelled { imageTask = nil; return }
            let target = final.appending(path: file.path)
            if ImageFileCheck.sizeMatches(target, file) {
                done += file.sizeBytes
                if !quiet { imageState = .downloading(Double(done) / total) }
                continue
            }
            let root = staging.appending(path: String(index), directoryHint: .isDirectory)
            let downloader = FileDownloader(
                source: .huggingFace(id: spec.repo, globs: [spec.remotePath(file)]),
                destination: root,
                configuration: .background(withIdentifier: "com.grahamdeno.hope.image.\(spec.kind.rawValue).\(index)")
            )
            let base = done
            var attempt = 0
            while true {
                do {
                    try await downloader.download { [weak self] fraction in
                        await MainActor.run {
                            guard let self, !quiet, case .downloading = self.imageState else { return }
                            self.imageState = .downloading((Double(base) + fraction * Double(file.sizeBytes)) / total)
                        }
                    }
                    break
                } catch {
                    attempt += 1
                    if Task.isCancelled { imageTask = nil; return }
                    if attempt >= 5 {
                        if !quiet { imageState = .failed("The image model download stopped: \(error.localizedDescription)") }
                        imageTask = nil
                        return
                    }
                    try? await Task.sleep(for: .seconds(Double(attempt * 5)))
                }
            }
            let downloaded = downloader.destination.appending(path: spec.remotePath(file))
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            do {
                try FileManager.default.moveItem(at: downloaded, to: target)
            } catch {
                if !quiet { imageState = .failed("Could not save the image model: \(error.localizedDescription)") }
                imageTask = nil
                return
            }
            try? FileManager.default.removeItem(at: root)
            done += file.sizeBytes
            fetched.append(file)
        }
        if quiet {
            // Only the files fetched now are checked; the rest passed when they were installed.
            let toCheck = fetched
            let ok = await Task.detached(priority: .utility) {
                toCheck.allSatisfy { ImageFileCheck.verify(final.appending(path: $0.path), $0) }
            }.value
            if !ok { for file in toCheck { try? FileManager.default.removeItem(at: final.appending(path: file.path)) } }
            try? FileManager.default.removeItem(at: staging)
            protectTree(final)
            imageTask = nil
            return
        }
        imageState = .checking
        let ok = await Task.detached(priority: .userInitiated) {
            spec.files.allSatisfy { ImageFileCheck.verify(final.appending(path: $0.path), $0) }
        }.value
        guard ok else {
            try? FileManager.default.removeItem(at: final)
            imageState = .failed("The image model did not pass its check. Try again.")
            imageTask = nil
            return
        }
        try? FileManager.default.removeItem(at: staging)
        // Only one image model is kept on the phone, and only one is ever loaded.
        for other in ImageModelSpec.Kind.allCases where other != spec.kind && other != fallbackKind {
            try? FileManager.default.removeItem(at: Self.imageFolder(other))
        }
        try? spec.kind.rawValue.write(to: Self.imageMarkerURL, atomically: true, encoding: .utf8)
        Storage.protectModel(Self.imageMarkerURL)
        protectTree(final)
        UserDefaults.standard.set(false, forKey: "imageDownloadStarted")
        imageState = .ready
        imageTask = nil
    }

    // MARK: Private model (his private GitHub release)

    /// Where the private model install is, for Settings. Nil when none is running.
    private(set) var privateInstall: PrivateModelInstall.Status?
    var privateRepo: String {
        get { UserDefaults.standard.string(forKey: "privateModelRepo") ?? PrivateModelInstall.defaultRepo }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "privateModelRepo") }
    }
    /// The private model's own name, from its manifest.
    var privateModelName: String? { UserDefaults.standard.string(forKey: "privateModelName") }

    /// Downloads the private model from the latest release of `privateRepo` with his token from the
    /// Keychain, checks every file, compiles it on the phone, then makes it the photo model.
    /// A public photo model already on the phone keeps working until this finishes, then it is removed.
    func installPrivateModel() {
        ModelsTokenSeed.seedKeychainIfNeeded()
        guard canUseSDXL else {
            privateInstall = .failed("This phone doesn't have the memory for SDXL-family models.")
            return
        }
        guard let token = PrivateModelToken.read() else {
            privateInstall = .failed(PrivateModelInstaller.InstallError.noToken.localizedDescription)
            return
        }
        if imageTask != nil {
            imageTask?.cancel()
            imageTask = nil
        }
        UserDefaults.standard.set(true, forKey: "imageKindChosen")
        let installer = PrivateModelInstaller(repo: privateRepo, token: token)
        privateInstall = .working("Checking the release…", 0)
        imageTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.runPrivateInstall(installer)
            } catch is CancellationError {
                self.privateInstall = nil
            } catch {
                self.privateInstall = .failed(error.localizedDescription)
            }
            self.imageTask = nil
        }
    }

    private func runPrivateInstall(_ installer: PrivateModelInstaller) async throws {
        let (tag, assets) = try await installer.latestAssets()
        guard !PrivateModelRelease.broken.contains(tag) else {
            throw PrivateModelInstaller.InstallError.badManifest("release \(tag) is the old one that made textured photos; a fixed release is needed")
        }
        let manifest = try await installer.manifest(from: assets)
        let root = Self.imageRoot
        let staging = root.appending(path: "staging-private", directoryHint: .isDirectory)
        let building = root.appending(path: "building-private", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: building, withIntermediateDirectories: true)
        Storage.protectModel(staging)
        Storage.protectModel(building)
        let total = Double(max(1, manifest.totalBytes))
        var done: Int64 = 0
        let background = UIApplication.shared.beginBackgroundTask(withName: "private-model") {}
        defer { UIApplication.shared.endBackgroundTask(background) }
        for (index, file) in manifest.files.enumerated() {
            try Task.checkCancellation()
            let target = (file.path.contains(".mlpackage/") ? staging : building).appending(path: file.path)
            let base = done
            privateInstall = .working("Downloading \(index + 1) of \(manifest.files.count)…", Double(base) / total)
            try await installer.fetch(file, assets: assets, to: target) { [weak self] written in
                Task { @MainActor [weak self] in
                    self?.privateInstall = .working("Downloading \(index + 1) of \(manifest.files.count)…", Double(base + written) / total)
                }
            }
            Storage.protectModel(target)
            done += file.size
        }
        // Compile each Core ML package for this phone; each package is removed once compiled.
        for (index, package) in manifest.packages.enumerated() {
            try Task.checkCancellation()
            privateInstall = .working("Preparing the model for this phone (\(index + 1) of \(manifest.packages.count)). This can take a few minutes…", 1)
            try await PrivateModelInstaller.compile(package: package, in: staging, to: building)
        }
        try? FileManager.default.removeItem(at: staging)
        try Data().write(to: building.appending(path: PrivateModelInstall.readyMarker))
        protectTree(building)
        // Swap it in, then remove the public photo models. They are not kept as a fallback.
        await ImageEngine.shared.unload()
        let final = Self.imageFolder(.privateModel)
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: building, to: final)
        UserDefaults.standard.set(manifest.name, forKey: "privateModelName")
        UserDefaults.standard.set(tag, forKey: "privateModelTag")
        imageKind = .privateModel
        UserDefaults.standard.set(ImageModelSpec.Kind.privateModel.rawValue, forKey: "imageKind")
        try? ImageModelSpec.Kind.privateModel.rawValue.write(to: Self.imageMarkerURL, atomically: true, encoding: .utf8)
        Storage.protectModel(Self.imageMarkerURL)
        imageState = .ready
        removePublicPhotoModels()
        privateInstall = .installed
    }

    func cancelPrivateInstall() {
        imageTask?.cancel()
        // Stopped by him: not started again on its own (Settings can still start it).
        UserDefaults.standard.set(true, forKey: "privateAutoInstallStopped")
    }

    /// With a token in the Keychain (built in or his), the private model is fetched and installed
    /// on its own once the chat model is ready. It does not wait for a public photo model. A broken
    /// release on the phone (illustrated-v1 made only textures) is replaced on its own, once per
    /// launch, even if he stopped a first install before. When the private model is already in
    /// place, the public photo models are removed.
    func autoInstallPrivateModelIfNeeded() {
        ModelsTokenSeed.seedKeychainIfNeeded()
        guard canUseSDXL, privateInstall == nil else { return }
        if Self.privatePhotoModelReady() {
            adoptPrivatePhotoModel()
            return
        }
        guard state == .ready, PrivateModelToken.read() != nil else { return }
        if privateModelNeedsUpdate || !UserDefaults.standard.bool(forKey: "privateAutoInstallStopped") {
            installPrivateModel()
        }
    }

    /// The private model is on the phone and is not a release that has to be replaced.
    private static func privatePhotoModelReady() -> Bool {
        imageFilesPresent(ImageModelCatalog.privateModel)
            && !PrivateModelRelease.needsReplacing(installedTag: UserDefaults.standard.string(forKey: "privateModelTag"))
    }

    /// Makes the installed private model the photo model and deletes the public ones.
    private func adoptPrivatePhotoModel() {
        imageKind = .privateModel
        UserDefaults.standard.set(ImageModelSpec.Kind.privateModel.rawValue, forKey: "imageKind")
        try? ImageModelSpec.Kind.privateModel.rawValue.write(to: Self.imageMarkerURL, atomically: true, encoding: .utf8)
        Storage.protectModel(Self.imageMarkerURL)
        imageState = .ready
        removePublicPhotoModels()
    }

    /// Deletes SD 1.5, Apple's SDXL build and the public WAI-Illustrious download, including a
    /// half-finished download and any copy kept as a fallback.
    private func removePublicPhotoModels() {
        for kind in ImageModelCatalog.retiredFromPhone {
            try? FileManager.default.removeItem(at: Self.imageFolder(kind))
            try? FileManager.default.removeItem(at: Self.imageRoot.appending(path: "staging-\(kind.rawValue)", directoryHint: .isDirectory))
        }
        if let old = fallbackKind, ImageModelCatalog.retiredFromPhone.contains(old) {
            fallbackKind = nil
        }
        if imageKind == .privateModel {
            imageFallbackNote = nil
            // Leftovers from an interrupted private install. The finished model lives in its own folder.
            try? FileManager.default.removeItem(at: Self.imageRoot.appending(path: "staging-private", directoryHint: .isDirectory))
            try? FileManager.default.removeItem(at: Self.imageRoot.appending(path: "building-private", directoryHint: .isDirectory))
        }
    }

    /// True when the private model on the phone is a broken release that has to be downloaded again.
    /// Pictures are not made with it in the meantime.
    var privateModelNeedsUpdate: Bool {
        Self.imageFilesPresent(ImageModelCatalog.privateModel)
            && PrivateModelRelease.needsReplacing(installedTag: UserDefaults.standard.string(forKey: "privateModelTag"))
    }

    // MARK: Vision model (seeing his photos)

    static var visionRoot: URL {
        let url = modelsRoot.appending(path: "Vision", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        Storage.protectModel(url)
        return url
    }

    private static var visionMarkerURL: URL { visionRoot.appending(path: "installed.txt") }

    private static func visionDownloader(_ spec: VisionModelSpec) -> FileDownloader {
        FileDownloader(
            source: .huggingFace(id: spec.model.repo, globs: [spec.model.fileName, spec.projector.fileName]),
            destination: visionRoot,
            configuration: .background(withIdentifier: "com.grahamdeno.hope.vision")
        )
    }

    private static func visionFiles(_ spec: VisionModelSpec) -> (model: URL, projector: URL) {
        let folder = visionDownloader(spec).destination
        return (folder.appending(path: spec.model.fileName), folder.appending(path: spec.projector.fileName))
    }

    private static func visionInstalled(_ spec: VisionModelSpec) -> Bool {
        guard let marker = try? String(contentsOf: visionMarkerURL, encoding: .utf8),
              marker.trimmingCharacters(in: .whitespacesAndNewlines) == spec.model.fileName else { return false }
        let files = visionFiles(spec)
        return FileManager.default.fileExists(atPath: files.model.path) && FileManager.default.fileExists(atPath: files.projector.path)
    }

    /// The checked model and projector, once installed.
    var visionURLs: (model: URL, projector: URL)? {
        visionState == .ready ? Self.visionFiles(visionSpec) : nil
    }

    func startVisionDownload() {
        guard visionTask == nil, visionState != .ready else { return }
        let spec = visionSpec
        UserDefaults.standard.set(true, forKey: "visionDownloadStarted")
        visionState = .downloading(0)
        visionTask = Task { [weak self] in
            await self?.runVisionDownload(spec)
        }
    }

    private func runVisionDownload(_ spec: VisionModelSpec) async {
        let downloader = Self.visionDownloader(spec)
        try? FileManager.default.createDirectory(at: downloader.destination, withIntermediateDirectories: true)
        Storage.protectModel(downloader.destination)
        var attempt = 0
        while !Task.isCancelled {
            do {
                try await downloader.download { [weak self] fraction in
                    await MainActor.run {
                        guard let self, case .downloading = self.visionState else { return }
                        self.visionState = .downloading(min(max(fraction, 0), 1))
                    }
                }
                break
            } catch {
                attempt += 1
                if Task.isCancelled { break }
                if attempt >= 5 {
                    visionState = .failed("The download stopped: \(error.localizedDescription)")
                    visionTask = nil
                    return
                }
                try? await Task.sleep(for: .seconds(Double(attempt * 5)))
            }
        }
        if Task.isCancelled { visionTask = nil; return }
        visionState = .checking
        let files = Self.visionFiles(spec)
        let result = await Task.detached(priority: .userInitiated) { () -> ModelCheckError? in
            for (file, expected) in [(files.model, spec.model), (files.projector, spec.projector)] {
                if case .failure(let error) = ModelCheck.verify(file: file, expected: expected) { return error }
            }
            return nil
        }.value
        if let result {
            try? FileManager.default.removeItem(at: files.model)
            try? FileManager.default.removeItem(at: files.projector)
            try? FileManager.default.removeItem(at: downloader.destination.appending(path: ".filesmeta"))
            visionState = .failed(result.message)
            visionTask = nil
            return
        }
        Storage.protectModel(files.model)
        Storage.protectModel(files.projector)
        try? spec.model.fileName.write(to: Self.visionMarkerURL, atomically: true, encoding: .utf8)
        Storage.protectModel(Self.visionMarkerURL)
        UserDefaults.standard.set(false, forKey: "visionDownloadStarted")
        visionState = .ready
        visionTask = nil
    }

    /// Removes the vision model from the phone (Settings). Photos already described keep their description.
    func removeVision() {
        visionTask?.cancel()
        visionTask = nil
        try? FileManager.default.removeItem(at: Self.visionRoot)
        UserDefaults.standard.set(false, forKey: "visionDownloadStarted")
        visionState = .missing
    }

    func retryVision() {
        visionState = .missing
        startVisionDownload()
    }

    private func protectTree(_ url: URL) {
        Storage.protectModel(url)
        let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for item in items { Storage.protectModel(item) }
    }
}

enum ImageFileCheck {
    nonisolated static func sizeMatches(_ url: URL, _ file: ImageModelFile) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? -1
        return size == file.sizeBytes
    }

    nonisolated static func verify(_ url: URL, _ file: ImageModelFile) -> Bool {
        guard sizeMatches(url, file) else { return false }
        guard let expected = file.sha256 else { return true }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data? = autoreleasepool { try? handle.read(upToCount: 8 * 1024 * 1024) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined() == expected
    }
}

struct ModelCheckError: Error {
    let message: String
}

enum ModelCheck {
    /// Confirms the file is a GGUF and, for a known model, that its size and SHA-256 match
    /// what Hugging Face publishes.
    nonisolated static func verify(file: URL, expected: ModelSpec?) -> Result<Int64, ModelCheckError> {
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            return .failure(ModelCheckError(message: "The model file is missing."))
        }
        defer { try? handle.close() }
        let magic = (try? handle.read(upToCount: 4)) ?? Data()
        guard magic == Data("GGUF".utf8) else {
            return .failure(ModelCheckError(message: "That file is not a GGUF model."))
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
        guard let expected else { return .success(size) }
        guard size == expected.sizeBytes else {
            return .failure(ModelCheckError(message: "The model file is the wrong size. Try again."))
        }
        try? handle.seek(toOffset: 0)
        var hasher = SHA256()
        while true {
            let chunk: Data? = autoreleasepool { try? handle.read(upToCount: 8 * 1024 * 1024) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expected.sha256 else {
            return .failure(ModelCheckError(message: "The model file did not pass its check. Try again."))
        }
        return .success(size)
    }
}

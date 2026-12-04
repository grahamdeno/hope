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

    /// The alternative chat models and the draft model from his private release.
    let hosted = HostedModelStore()
    /// Portrait and landscape packs for the photo models.
    let shapes = ShapePackStore()

    /// The optional vision model, downloaded the first time he attaches a photo (or from Settings).
    private(set) var visionState: State = .missing
    let visionSpec = VisionCatalog.current
    private var visionTask: Task<Void, Never>?
    /// One automatic download or warmup at a time. Nil when none is running.
    private var prepTask: Task<Void, Never>?
    /// Set while a warmup (loading a model once, then unloading it) is running, in words
    /// ("the picture model"). The chat reads it to say why she hasn't started yet.
    private(set) var warmingNow: String?
    /// True while the chat is writing or loading. Automatic prep never starts a step then: its
    /// warmups and unloads take the models the reply needs (build 32: dots for minutes).
    var chatIsActive: () -> Bool = { false }
    /// A step failed this launch. The next time Hope comes to the front, it may try again.
    private var prepPaused = false
    private var characterPrepSkipped = false
    private var shapePrepSkipped = false
    private var visionPrepSkipped = false
    /// A hosted file that failed this launch. Tried again the next time Hope is opened.
    private var hostedPrepSkipped: Set<String> = []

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
        if canUseSDXL, Self.privatePhotoModelReady(), imageKind != .character {
            adoptPrivatePhotoModel()
        } else if canUseSDXL, imageKind == .character, Self.imageFilesPresent(ImageModelCatalog.character) {
            // Her character model stays the photo model. Public copies are unused.
            imageState = .ready
            removePublicPhotoModels()
        } else if Self.imageMarkerKind() == imageKind {
            imageState = .ready
            // Installs from before "Her look from a photo" lack the small VAE encoder; fetch it quietly.
            // A phone on a public photo model does not top that model up: the private model replaces it.
            let publicPhoto = canUseSDXL && ImageModelCatalog.retiredFromPhone.contains(imageKind)
            if !publicPhoto, !Self.imageFilesPresent(imageSpec) { topUpImageFiles() }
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

    /// The chat model file to load: his pick in Settings when it's downloaded, else the installed one.
    var modelURL: URL? {
        guard installed != nil else { return nil }
        return hosted.chosenURL ?? installed.flatMap(Self.fileURL(for:))
    }

    /// Size of the file `modelURL` points at.
    var modelBytes: Int64 {
        if hosted.chosenURL != nil, let size = hosted.choice.hosted?.size { return size }
        return installed?.sizeBytes ?? 0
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

    /// The picture model's state, for the Studio readiness check.
    var pictureReadiness: StudioReadiness.Model {
        switch imageState {
        case .ready: .ready
        case .missing: .missing
        case .checking: .checking
        case .downloading(let f): .downloading(f)
        case .failed(let why): .failed(why)
        }
    }
    /// Her chat model (Lexi, or the hosted one he chose) is on the phone. A hosted model that's
    /// downloaded but not chosen changes nothing here.
    var chatReady: Bool { state == .ready && installed != nil }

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
    /// Public photo models are not switched to on a phone that uses a private photo model.
    func useImageModel(_ kind: ImageModelSpec.Kind) {
        guard kind != imageKind || imageState != .ready else { return }
        if canUseSDXL, ImageModelCatalog.retiredFromPhone.contains(kind) { return }
        UserDefaults.standard.set(true, forKey: "imageKindChosen")
        imageFallbackNote = nil
        fallbackKind = nil
        if ImageModelCatalog.spec(kind).isXL && !canUseSDXL { return }
        if kind == .character {
            // A ready marker from an older release is not this build's model. Picking her character
            // model downloads `CharacterModel.tag` instead of switching onto the files already there.
            if Self.characterInstallIsCurrent() {
                // The private release stays on the phone. A public model is not kept as a fallback.
                if imageKind != .character, !imageKind.isPrivateRelease, Self.imageFilesPresent(imageSpec) {
                    fallbackKind = imageKind
                }
                imageKind = kind
                UserDefaults.standard.set(kind.rawValue, forKey: "imageKind")
                try? kind.rawValue.write(to: Self.imageMarkerURL, atomically: true, encoding: .utf8)
                Storage.protectModel(Self.imageMarkerURL)
                imageState = .ready
                removePublicPhotoModels()
            } else {
                installCharacterModel()
            }
            return
        }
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

    /// A photo-model download that was cancelled to start a private install never reports back, so its
    /// "Downloading" state would stay on and grey out the photo model picker in Settings for good.
    private func releaseStuckImageState() {
        switch imageState {
        case .downloading, .checking:
            imageState = Self.imageFilesPresent(imageSpec) ? .ready : .missing
        default:
            break
        }
    }

    func retryImage() {
        if imageKind == .character {
            installCharacterModel()
            return
        }
        if canUseSDXL || imageKind == .privateModel || privateInstall != nil {
            installPrivateModel()
            return
        }
        imageState = .missing
        startImageDownload()
    }

    static func imageFilesPresent(_ spec: ImageModelSpec) -> Bool {
        let folder = imageFolder(spec.kind)
        if spec.kind.isPrivateRelease {
            return FileManager.default.fileExists(atPath: folder.appending(path: PrivateModelInstall.readyMarker).path)
        }
        return spec.files.allSatisfy { ImageFileCheck.sizeMatches(folder.appending(path: $0.path), $0) }
    }

    /// True when image-to-image from her reference photo can run with the installed model.
    var canUseReference: Bool {
        imageState == .ready && imageSpec.supportsReference && Self.imageFilesPresent(imageSpec)
    }

    /// Downloads only the files that are missing, without leaving the chat or showing progress.
    /// Public photo models are not topped up on a phone that uses a private photo model.
    private func topUpImageFiles() {
        guard imageTask == nil, !imageKind.isPrivateRelease else { return }
        if canUseSDXL, ImageModelCatalog.retiredFromPhone.contains(imageKind) { return }
        let spec = imageSpec
        imageTask = Task { [weak self] in
            await self?.runImageDownload(spec, quiet: true)
        }
    }

    func startImageDownload() {
        guard imageTask == nil else { return }
        if canUseSDXL, ImageModelCatalog.retiredFromPhone.contains(imageKind) {
            if Self.privatePhotoModelReady() {
                adoptPrivatePhotoModel()
                return
            }
            installPrivateModel()
            return
        }
        if imageKind == .character {
            installCharacterModel()
            return
        }
        if imageKind == .privateModel {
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
    /// Her character model and the private release are not removed by this.
    func imageRenderSucceeded() {
        consecutiveImageFailures = 0
        guard let old = fallbackKind, old != imageKind else { fallbackKind = nil; return }
        if !old.isPrivateRelease {
            try? FileManager.default.removeItem(at: Self.imageFolder(old))
            shapes.discard(old)
        }
        fallbackKind = nil
    }

    /// A photo failed (an error or a model that never started). Returns true when the photo model
    /// was switched back to the previous one that worked, so the photo can be tried again at once.
    /// A phone on a private photo model does not download a public photo model as a fallback.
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
        // A public download must not remove her character model or the private release.
        for other in ImageModelSpec.Kind.allCases where other != spec.kind && other != fallbackKind && !other.isPrivateRelease {
            try? FileManager.default.removeItem(at: Self.imageFolder(other)); shapes.discard(other)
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
    /// Her character-model download is left to finish; this starts once that task is free.
    func installPrivateModel() {
        guard canUseSDXL else {
            privateInstall = .failed("This phone doesn't have the memory for SDXL-family models.")
            return
        }
        ModelsTokenSeed.seedKeychainIfNeeded()
        guard let token = PrivateModelToken.read() else {
            privateInstall = .failed(PrivateModelInstaller.InstallError.noToken.localizedDescription)
            return
        }
        if case .working = characterInstall { return }
        if imageTask != nil {
            imageTask?.cancel()
            imageTask = nil
            releaseStuckImageState()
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
        try await runPrivateInstall(installer, tag: tag, assets: assets, kind: .privateModel) { [weak self] in self?.privateInstall = $0 }
    }

    private func runPrivateInstall(_ installer: PrivateModelInstaller, tag: String, assets: [PrivateModelInstaller.Asset],
                                   kind: ImageModelSpec.Kind, activate: Bool = true,
                                   report: @escaping @MainActor @Sendable (PrivateModelInstall.Status) -> Void) async throws {
        let manifest = try await installer.manifest(from: assets)
        let root = Self.imageRoot
        let suffix = kind == .privateModel ? "private" : kind.rawValue
        let staging = root.appending(path: "staging-\(suffix)", directoryHint: .isDirectory)
        let building = root.appending(path: "building-\(suffix)", directoryHint: .isDirectory)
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
            report(.working("Downloading \(index + 1) of \(manifest.files.count)…", Double(base) / total))
            try await installer.fetch(file, assets: assets, to: target) { written in
                Task { @MainActor in
                    report(.working("Downloading \(index + 1) of \(manifest.files.count) · \(ByteCountFormatter.string(fromByteCount: base + written, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: manifest.totalBytes, countStyle: .file))", Double(base + written) / total))
                }
            }
            Storage.protectModel(target)
            done += file.size
        }
        // Compile each Core ML package for this phone; each package is removed once compiled.
        for (index, package) in manifest.packages.enumerated() {
            try Task.checkCancellation()
            report(.working("Preparing the model for this phone (\(index + 1) of \(manifest.packages.count)). This can take a few minutes…", 1))
            try await PrivateModelInstaller.compile(package: package, in: staging, to: building)
        }
        try? FileManager.default.removeItem(at: staging)
        try Data().write(to: building.appending(path: PrivateModelInstall.readyMarker))
        protectTree(building)
        if !activate {
            // On the phone, beside the photo model he is using. His choice does not change, and the
            // other models stay. A comic or a photo may still have this folder loaded, so the swap
            // waits until that draw finishes and the pipeline is dropped.
            if kind == .character { try await unloadImageEngineWhenIdle() }
            let final = Self.imageFolder(kind)
            try? FileManager.default.removeItem(at: final)
            try FileManager.default.moveItem(at: building, to: final)
            UserDefaults.standard.set(tag, forKey: Self.releaseTagKey(kind))
            UserDefaults.standard.set(false, forKey: "characterAlongsidePending")
            if imageKind == kind { imageState = .ready }
            return
        }
        // Swap it in, then remove the public photo models. Her character model and the private
        // release stay on the phone; they are not a fallback copy of a public model.
        await ImageEngine.shared.unload()
        let final = Self.imageFolder(kind)
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: building, to: final)
        if kind == .privateModel {
            UserDefaults.standard.set(manifest.name, forKey: "privateModelName")
        }
        UserDefaults.standard.set(tag, forKey: Self.releaseTagKey(kind))
        imageKind = kind
        UserDefaults.standard.set(kind.rawValue, forKey: "imageKind")
        try? kind.rawValue.write(to: Self.imageMarkerURL, atomically: true, encoding: .utf8)
        Storage.protectModel(Self.imageMarkerURL)
        imageState = .ready
        removePublicPhotoModels()
        report(.installed)
    }

    // MARK: Her character model (fixed private release, t139)

    /// Where her character model's download is, for Settings. Nil when none is running.
    private(set) var characterInstall: PrivateModelInstall.Status?

    /// Downloads her character model on demand (resumable: verified files are kept and a file cut
    /// off part-way carries on from where it stopped), compiles it here and, when `activate` is
    /// true, makes it the photo model. Automatic prep passes false so photos stay on the model he
    /// is already using.
    func installCharacterModel(activate: Bool = true) {
        guard canUseSDXL else {
            characterInstall = .failed("This phone doesn't have the memory for SDXL-family models.")
            return
        }
        ModelsTokenSeed.seedKeychainIfNeeded()
        guard let token = PrivateModelToken.read() else {
            characterInstall = .failed(PrivateModelInstaller.InstallError.noToken.localizedDescription)
            return
        }
        if case .working = privateInstall { return }
        if imageTask != nil {
            imageTask?.cancel()
            imageTask = nil
            releaseStuckImageState()
        }
        if activate {
            UserDefaults.standard.set(true, forKey: "imageKindChosen")
            UserDefaults.standard.set(false, forKey: Self.characterAlongsideStoppedKey)
            UserDefaults.standard.removeObject(forKey: Self.characterAlongsideStoppedTagKey)
        } else if characterAutoFetchStopped {
            characterPrepSkipped = true
            return
        }
        let installer = PrivateModelInstaller(repo: PrivateModelInstall.defaultRepo, token: token)
        characterInstall = .working("Checking the release…", 0)
        let job = Self.characterJobID
        UserDefaults.standard.set(true, forKey: activate ? "characterInstallPending" : "characterAlongsidePending")
        BackgroundRender.shared.begin(job: job, work: .download, seed: nil) { [weak self] in self?.imageTask?.cancel() }
        JobCenter.shared.track(job, kind: .download, title: "Her character model",
                               cancel: { [weak self] in self?.cancelCharacterInstall() },
                               pause: { [weak self] in self?.imageTask?.cancel() },
                               resume: { [weak self] in self?.installCharacterModel(activate: activate) })
        imageTask = Task { [weak self] in
            guard let self else { return }
            var produced = false
            do {
                let assets = try await installer.assets(tag: CharacterModel.tag)
                try await self.runPrivateInstall(installer, tag: CharacterModel.tag, assets: assets, kind: .character, activate: activate) { [weak self] status in
                    self?.characterInstall = status
                    if case .working(let what, let fraction) = status {
                        BackgroundRender.shared.progress(job: job, fraction: fraction)
                        JobCenter.shared.progress(job, fraction, detail: what)
                    }
                }
                produced = true
                UserDefaults.standard.set(false, forKey: "characterInstallPending")
                UserDefaults.standard.set(false, forKey: "characterAlongsidePending")
                if !activate { self.characterInstall = nil }
            } catch is CancellationError {
                self.characterInstall = .failed("Stopped. Tap Download to carry on from where it stopped.")
            } catch {
                self.characterInstall = .failed(error.localizedDescription)
            }
            BackgroundRender.shared.end(job: job, produced: produced, keepQueued: false)
            self.imageTask = nil
            if produced {
                JobCenter.shared.finish(job, .done)
            } else if JobCenter.shared.board.entry(job)?.status == .paused {
                JobCenter.shared.setAside(job, detail: "Paused. It carries on from where it stopped when you resume it.")
            } else if case .failed(let why) = self.characterInstall {
                JobCenter.shared.finish(job, .failed, reason: why)
            }
        }
    }

    static let characterJobID = UUID(uuidString: "6C1A7A00-0000-4000-8000-000000000139")!

    /// He tapped Stop: kept files stay, so Download carries on; it isn't started again on its own.
    func cancelCharacterInstall() {
        let alongside = UserDefaults.standard.bool(forKey: "characterAlongsidePending")
        UserDefaults.standard.set(false, forKey: "characterInstallPending")
        UserDefaults.standard.set(false, forKey: "characterAlongsidePending")
        if alongside {
            UserDefaults.standard.set(true, forKey: Self.characterAlongsideStoppedKey)
            UserDefaults.standard.set(CharacterModel.tag, forKey: Self.characterAlongsideStoppedTagKey)
        }
        characterPrepSkipped = true
        imageTask?.cancel()
    }

    /// Back in the app (or a relaunch): a character download the system cut off carries on.
    /// One he started himself becomes the photo model. One the prep switch started does not.
    func resumeCharacterIfPending() {
        guard imageTask == nil else { return }
        let installPending = UserDefaults.standard.bool(forKey: "characterInstallPending")
        let alongsidePending = UserDefaults.standard.bool(forKey: "characterAlongsidePending")
        guard installPending || alongsidePending else { return }
        // A finished install writes the tag before it clears these flags. An update of an older
        // release keeps that release's ready marker until the new files are moved in, so a pending
        // flag with a stale tag still has a download to finish.
        if Self.characterInstallIsCurrent() {
            UserDefaults.standard.set(false, forKey: "characterInstallPending")
            UserDefaults.standard.set(false, forKey: "characterAlongsidePending")
            return
        }
        if installPending {
            installCharacterModel()
        } else {
            installCharacterModel(activate: false)
        }
    }

    /// Settings: replace an older character release without switching the photo model.
    /// A stop of the automatic download does not block this.
    func updateCharacterModel() {
        UserDefaults.standard.set(false, forKey: Self.characterAlongsideStoppedKey)
        UserDefaults.standard.removeObject(forKey: Self.characterAlongsideStoppedTagKey)
        installCharacterModel(activate: false)
    }

    func cancelPrivateInstall() {
        imageTask?.cancel()
        // Stopped by him: not started again on its own (Settings can still start it).
        UserDefaults.standard.set(true, forKey: "privateAutoInstallStopped")
    }

    /// With a token in the Keychain (built in or his), a public photo model is replaced by the private
    /// one, and public copies are removed once a private photo model is in place. Her character model,
    /// when it is already the photo model, stays; public copies are still removed.
    func autoInstallPrivateModelIfNeeded() {
        retirePublicPhotoModelsIfNeeded()
    }

    /// On a phone that can run it, the private model is the photo model unless her character model
    /// already is. SD 1.5, Apple's SDXL build and the public WAI-Illustrious download are not kept
    /// once that private model is installed and is not the broken illustrated-v1 release. A public
    /// copy that is still the working model stays until the private install finishes.
    private func retirePublicPhotoModelsIfNeeded() {
        ModelsTokenSeed.seedKeychainIfNeeded()
        guard canUseSDXL else { return }
        if case .working = privateInstall { return }
        if ImageEngine.shared.activity.isBusy { return }
        if imageKind == .character {
            // She stays on her character model. Public copies go once that model is on the phone.
            if Self.imageFilesPresent(ImageModelCatalog.character) {
                removePublicPhotoModels()
            }
            return
        }
        if Self.privatePhotoModelReady() {
            adoptPrivatePhotoModel()
            return
        }
        guard privateInstall == nil, state == .ready, imageTask == nil, PrivateModelToken.read() != nil else { return }
        let onPublic = ImageModelCatalog.retiredFromPhone.contains(imageKind)
        guard onPublic || imageKind == .privateModel else { return }
        // A broken release on the phone (illustrated-v1 made only textures) is replaced on its own,
        // once per launch, even if he stopped a first install before. Only when it is the photo model.
        if imageKind == .privateModel, privateModelNeedsUpdate {
            installPrivateModel()
            return
        }
        if !UserDefaults.standard.bool(forKey: "privateAutoInstallStopped") {
            installPrivateModel()
        }
    }

    /// The private model is on the phone and is not a release that has to be replaced.
    private static func privatePhotoModelReady() -> Bool {
        imageFilesPresent(ImageModelCatalog.privateModel)
            && !PrivateModelRelease.needsReplacing(installedTag: UserDefaults.standard.string(forKey: "privateModelTag"))
    }

    /// Makes the installed private model the photo model and deletes the public ones.
    /// Her character model is left on disk.
    private func adoptPrivatePhotoModel() {
        imageKind = .privateModel
        UserDefaults.standard.set(ImageModelSpec.Kind.privateModel.rawValue, forKey: "imageKind")
        try? ImageModelSpec.Kind.privateModel.rawValue.write(to: Self.imageMarkerURL, atomically: true, encoding: .utf8)
        Storage.protectModel(Self.imageMarkerURL)
        imageState = .ready
        removePublicPhotoModels()
    }

    /// Deletes SD 1.5, Apple's SDXL build and the public WAI-Illustrious download, including a
    /// half-finished download, a shape pack, and any copy kept as a fallback. Her character model
    /// and the private release are not deleted.
    private func removePublicPhotoModels() {
        for kind in ImageModelCatalog.retiredFromPhone {
            try? FileManager.default.removeItem(at: Self.imageFolder(kind))
            try? FileManager.default.removeItem(at: Self.imageRoot.appending(path: "staging-\(kind.rawValue)", directoryHint: .isDirectory))
            shapes.discard(kind)
        }
        if let old = fallbackKind, ImageModelCatalog.retiredFromPhone.contains(old) {
            fallbackKind = nil
        }
        if imageKind == .privateModel || imageKind == .character {
            imageFallbackNote = nil
        }
        if imageKind == .privateModel, privateInstall == nil, characterInstall == nil {
            try? FileManager.default.removeItem(at: Self.imageRoot.appending(path: "staging-private", directoryHint: .isDirectory))
            try? FileManager.default.removeItem(at: Self.imageRoot.appending(path: "building-private", directoryHint: .isDirectory))
        }
    }

    /// The photo model in use, plus her character model when that release is installed beside it.
    /// Public photo models are left out on a phone that uses a private one, so their shape packs
    /// are not downloaded.
    func installedDrawingKinds() -> [ImageModelSpec.Kind] {
        var kinds: [ImageModelSpec.Kind] = []
        let publicPhoto = canUseSDXL && ImageModelCatalog.retiredFromPhone.contains(imageKind)
        if Self.imageFilesPresent(imageSpec), !publicPhoto {
            kinds.append(imageKind)
        }
        if imageKind != .character, Self.characterInstallIsCurrent() {
            kinds.append(.character)
        }
        return kinds
    }

    /// Fetches the portrait and landscape packs for the photo model in use (and her character model
    /// when comics draw with it) once, in the background. A pack that isn't published yet just leaves
    /// photos square.
    func fetchShapePacksIfNeeded() {
        guard imageState == .ready, !shapes.isWorking else { return }
        for kind in installedDrawingKinds() {
            let missing = [ImageShape.portrait, .landscape].contains { !ShapePackStore.isInstalled(kind, $0) }
            if missing, !UserDefaults.standard.bool(forKey: "shapePacksTried.\(kind.rawValue)") {
                UserDefaults.standard.set(true, forKey: "shapePacksTried.\(kind.rawValue)")
                shapes.install(kind)
                return
            }
        }
    }

    /// True when the private model on the phone is a broken release that has to be downloaded again.
    /// Pictures are not made with it in the meantime.
    var privateModelNeedsUpdate: Bool {
        Self.imageFilesPresent(ImageModelCatalog.privateModel)
            && PrivateModelRelease.needsReplacing(installedTag: UserDefaults.standard.string(forKey: "privateModelTag"))
    }

    /// Where an install records the release tag. Character uses `CharacterModel.installedTagKey`
    /// (`characterModelTag`); the private model keeps its own key.
    static func releaseTagKey(_ kind: ImageModelSpec.Kind) -> String {
        switch kind {
        case .character: CharacterModel.installedTagKey
        case .privateModel: "privateModelTag"
        default: "\(kind.rawValue)ModelTag"
        }
    }

    /// The character folder is `CharacterModel.tag`. A ready marker from `illustrated-v2-char` or
    /// any other tag is not current, so the next prep downloads the release this build names.
    static func characterInstallIsCurrent() -> Bool {
        CharacterModel.isInstalledCurrent(
            filesPresent: imageFilesPresent(ImageModelCatalog.character),
            installedTag: UserDefaults.standard.string(forKey: CharacterModel.installedTagKey)
        )
    }

    /// An older character release is on the phone. The ready marker is there, and `characterModelTag`
    /// is not this build's tag.
    var characterModelNeedsUpdate: Bool {
        Self.imageFilesPresent(ImageModelCatalog.character) && !Self.characterInstallIsCurrent()
    }

    private static let characterAlongsideStoppedKey = "characterAlongsideStopped"
    private static let characterAlongsideStoppedTagKey = "characterAlongsideStoppedTag"

    /// He stopped the automatic download of this build's character release. A stop recorded before
    /// the tag was saved still blocks a phone with no character model. It does not block a phone
    /// whose installed release is a different tag: that copy is replaced.
    private var characterAutoFetchStopped: Bool {
        guard UserDefaults.standard.bool(forKey: Self.characterAlongsideStoppedKey) else { return false }
        let stoppedTag = UserDefaults.standard.string(forKey: Self.characterAlongsideStoppedTagKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !stoppedTag.isEmpty { return stoppedTag == CharacterModel.tag }
        guard Self.imageFilesPresent(ImageModelCatalog.character) else { return true }
        let installed = UserDefaults.standard.string(forKey: CharacterModel.installedTagKey)
        return !CharacterModel.needsReplacing(installedTag: installed)
    }

    /// Waits out a picture that still has the image pipeline, then drops it. Replacing the character
    /// folder while a draw has it open would remove the files that draw is reading.
    private func unloadImageEngineWhenIdle() async throws {
        while true {
            try Task.checkCancellation()
            if ImageEngine.shared.activity.isBusy {
                try await Task.sleep(for: .milliseconds(200))
                continue
            }
            await ImageEngine.shared.unload()
            if !ImageEngine.shared.activity.isBusy { return }
        }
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

    // MARK: Automatic download and warmup

    /// Build 14 kept every chunk of a multi-GB file in memory while checking it, and also started the
    /// draft download while the chat model was loaded, until the phone ran out of memory. After that,
    /// shape packs and the draft stayed as Settings-only downloads. The check now frees each chunk,
    /// and this runs one model at a time with the chat model unloaded.
    ///
    /// Downloads keep their partial file (or a background transfer) if Hope leaves the foreground.
    /// Warmup (load, then unload) is not started on open while `ModelAutoFetch.warmupOnLaunch` is
    /// false. Loading the picture model here runs on the CPU and Neural Engine, cannot be stopped,
    /// and repeats on the next open if the app is closed before the warmed flag is saved. The first
    /// real photo still specializes that model. Background time is too short for a warmup anyway,
    /// and leaving the app pauses image work.
    ///
    /// Off: the private photo model still replaces a public one. No public photo model is downloaded.
    func kickModelPrep(isBusy: Bool, becameActive: Bool = false) {
        if becameActive { prepPaused = false }
        guard FeatureFlags.autoModelPrepOn else {
            retirePublicPhotoModelsIfNeeded()
            return
        }
        guard !isBusy, !prepPaused, UIApplication.shared.applicationState == .active, prepTask == nil else { return }
        prepTask = Task { [weak self] in
            await self?.runModelPrep()
            self?.prepTask = nil
        }
    }

    private enum PrepResult { case done, later, failed }

    /// Release picture model (build 33): model prep stops before its next step and waits for the
    /// next open of Hope (or Settings) to start again. A warmup already inside a load finishes first.
    func stopModelPrep() {
        prepTask?.cancel()
        prepPaused = true
    }

    private func runModelPrep() async {
        var spins = 0
        while spins < 12 {
            guard FeatureFlags.autoModelPrepOn, UIApplication.shared.applicationState == .active else { return }
            // He's chatting: nothing new starts. It carries on from the next step once the chat is idle.
            guard !chatIsActive() else { return }
            retirePublicPhotoModelsIfNeeded()
            if case .working = privateInstall {
                guard imageTask != nil else { return }
                let wait = await waitWhile { self.imageTask != nil }
                if wait == .later { return }
                continue
            }
            guard let step = ModelAutoFetch.next(prepInventory(), enabled: true) else { return }
            spins += 1
            switch await performPrep(step) {
            case .done: continue
            case .later: return
            case .failed:
                prepPaused = true
                return
            }
        }
    }

    private func prepInventory() -> ModelAutoFetch.Inventory {
        let hostedModel = hosted.choice.hosted
        let hostedReady = hostedModel.map { HostedModelStore.isReady($0) } ?? true
        let packs = [ImageShape.portrait, .landscape].allSatisfy { ShapePackStore.isInstalled(imageKind, $0) }
        let chatName = modelURL?.lastPathComponent ?? ""
        let visionName = visionSpec.model.fileName
        return ModelAutoFetch.Inventory(
            chatReady: state == .ready,
            photoReady: imageState == .ready,
            activePhoto: imageKind.rawValue,
            hostedID: hostedModel?.id,
            hostedReady: hostedReady || hostedModel.map { hostedPrepSkipped.contains($0.id) } == true,
            draftWanted: hosted.fasterReplies,
            draftReady: !hosted.fasterReplies || HostedModelStore.isReady(HostedCatalog.draft) || hostedPrepSkipped.contains(HostedCatalog.draft.id),
            characterReady: characterPrepSkipped || Self.characterInstallIsCurrent() || !canUseSDXL
                || characterAutoFetchStopped,
            shapePacksReady: shapePrepSkipped || packs || imageState != .ready,
            visionReady: visionPrepSkipped || visionState == .ready,
            photoWarmed: UserDefaults.standard.bool(forKey: "modelWarmed.photo.\(imageKind.rawValue)"),
            chatWarmed: chatName.isEmpty || UserDefaults.standard.bool(forKey: "modelWarmed.chat.\(chatName)"),
            visionWarmed: UserDefaults.standard.bool(forKey: "modelWarmed.vision.\(visionName)"),
            repairPrivate: privateModelNeedsUpdate
        )
    }

    private func performPrep(_ step: ModelAutoFetch.Step) async -> PrepResult {
        switch step {
        case .chatBase:
            if state == .ready { return .done }
            if downloadTask == nil { startDownload() }
            let wait = await waitWhile { self.downloadTask != nil }
            if wait == .later { return .later }
            return state == .ready ? .done : .failed
        case .currentPhoto:
            if imageState == .ready { return .done }
            if imageTask == nil { startImageDownload() }
            let wait = await waitWhile { self.imageTask != nil }
            if wait == .later { return .later }
            return imageState == .ready ? .done : .failed
        case .hostedChat(let id):
            return await fetchHosted(id)
        case .draft:
            await unloadEngines()
            return await fetchHosted(HostedCatalog.draft.id)
        case .character:
            // Files from an older release are not done. Prep downloads `CharacterModel.tag` beside
            // the photo model he is using, then the swap replaces the character folder.
            if Self.characterInstallIsCurrent() { return .done }
            await unloadEngines()
            if imageTask != nil {
                let wait = await waitWhile { self.imageTask != nil }
                if wait == .later { return .later }
            }
            if Self.characterInstallIsCurrent() { return .done }
            if imageTask == nil { installCharacterModel(activate: false) }
            let wait = await waitWhile { self.imageTask != nil }
            if wait == .later { return .later }
            if Self.characterInstallIsCurrent() { return .done }
            characterPrepSkipped = true
            return .done
        case .shapePacks:
            let kind = imageKind
            let ready = { [ImageShape.portrait, .landscape].allSatisfy { ShapePackStore.isInstalled(kind, $0) } }
            if ready() { return .done }
            await unloadEngines()
            if !shapes.isWorking { shapes.install(kind) }
            let wait = await waitWhile { self.shapes.isWorking }
            if wait == .later { return .later }
            if ready() { return .done }
            shapePrepSkipped = true
            return .done
        case .vision:
            if visionState == .ready { return .done }
            if visionTask == nil { startVisionDownload() }
            let wait = await waitWhile { self.visionTask != nil }
            if wait == .later { return .later }
            if visionState == .ready { return .done }
            visionPrepSkipped = true
            return .done
        case .repairPrivate:
            guard imageKind == .privateModel, privateModelNeedsUpdate else { return .done }
            if privateInstall == nil, imageTask == nil { installPrivateModel() }
            let wait = await waitWhile { self.imageTask != nil }
            if wait == .later { return .later }
            return privateModelNeedsUpdate ? .failed : .done
        case .warmPhoto:
            // `.later` stops this pass without writing the warmed flag, so turning
            // `warmupOnLaunch` back on tries the load again. It does not load the model.
            guard ModelAutoFetch.warmupOnLaunch else { return .later }
            return await warmActivePhoto()
        case .warmChat:
            guard ModelAutoFetch.warmupOnLaunch else { return .later }
            return await warmChatModel()
        case .warmVision:
            guard ModelAutoFetch.warmupOnLaunch else { return .later }
            return await warmVisionModel()
        }
    }

    private func fetchHosted(_ id: String) async -> PrepResult {
        guard let model = HostedCatalog.all.first(where: { $0.id == id }) else { return .done }
        if HostedModelStore.isReady(model) { return .done }
        if !hostedIsBusy(model) { hosted.download(model) }
        let wait = await waitWhile { self.hostedIsBusy(model) }
        if wait == .later { return .later }
        if HostedModelStore.isReady(model) { return .done }
        // One failed file does not block the other models. The next open tries it again.
        hostedPrepSkipped.insert(id)
        return .done
    }

    private func hostedIsBusy(_ model: HostedModel) -> Bool {
        switch hosted.state(model) {
        case .downloading, .checking: true
        default: false
        }
    }

    private func warmActivePhoto() async -> PrepResult {
        guard UIApplication.shared.applicationState == .active else { return .later }
        guard imageState == .ready else { return .done }
        guard !chatIsActive() else { return .later }
        warmingNow = "the picture model"
        defer { warmingNow = nil }
        await unloadEngines()
        let kind = imageKind
        let extras = [ImageShape.portrait, .landscape].filter { ShapePackStore.isInstalled(kind, $0) }
        let folders = [imageFolder] + extras.compactMap { shapes.folder(kind, $0, baseFolder: imageFolder) }
        for folder in folders {
            guard UIApplication.shared.applicationState == .active, !chatIsActive() else { return .later }
            do {
                try await ImageEngine.shared.warmUp(spec: imageSpec, folder: folder)
            } catch {
                return .failed
            }
        }
        UserDefaults.standard.set(true, forKey: "modelWarmed.photo.\(kind.rawValue)")
        return .done
    }

    private func warmChatModel() async -> PrepResult {
        guard UIApplication.shared.applicationState == .active else { return .later }
        guard let url = modelURL else { return .done }
        guard !chatIsActive() else { return .later }
        warmingNow = "her chat model"
        defer { warmingNow = nil }
        await unloadEngines()
        guard UIApplication.shared.applicationState == .active, !chatIsActive() else { return .later }
        await LLMEngine.shared.warmUp(modelURL: url, sizeBytes: modelBytes)
        UserDefaults.standard.set(true, forKey: "modelWarmed.chat.\(url.lastPathComponent)")
        return .done
    }

    private func warmVisionModel() async -> PrepResult {
        guard UIApplication.shared.applicationState == .active else { return .later }
        guard let urls = visionURLs else { return .done }
        guard !chatIsActive() else { return .later }
        warmingNow = "the vision model"
        defer { warmingNow = nil }
        await unloadEngines()
        guard UIApplication.shared.applicationState == .active, !chatIsActive() else { return .later }
        await VisionEngine.shared.warmUp(model: urls.model, projector: urls.projector)
        UserDefaults.standard.set(true, forKey: "modelWarmed.vision.\(visionSpec.model.fileName)")
        return .done
    }

    private func unloadEngines() async {
        await LLMEngine.shared.unload()
        await ImageEngine.shared.unload()
    }

    /// Waits while `busy` is true. `.later` when Hope is no longer in front (the partial file stays).
    private func waitWhile(_ busy: () -> Bool) async -> PrepResult {
        while busy() {
            if UIApplication.shared.applicationState != .active { return .later }
            try? await Task.sleep(for: .seconds(1))
        }
        return .done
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

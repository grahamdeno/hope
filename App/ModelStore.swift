import Foundation
import Observation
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
    private(set) var installed: InstalledModel?
    let recommended: ModelSpec = ModelCatalog.pick(physicalMemory: ProcessInfo.processInfo.physicalMemory)

    private var downloadTask: Task<Void, Never>?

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
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        Storage.protect(url)
        return url
    }

    private static var markerURL: URL { modelsRoot.appending(path: "installed.json") }
    private static var importedRoot: URL {
        let url = modelsRoot.appending(path: "imported", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    init() {
        if let data = try? Data(contentsOf: Self.markerURL),
           let model = try? JSONDecoder().decode(InstalledModel.self, from: data),
           let url = Self.fileURL(for: model),
           FileManager.default.fileExists(atPath: url.path) {
            installed = model
            state = .ready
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
        Storage.protect(downloader.destination)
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
            Storage.protect(file)
            let model = InstalledModel(
                fileName: file.lastPathComponent,
                displayName: spec?.displayName ?? file.deletingPathExtension().lastPathComponent,
                sizeBytes: size,
                checkedAt: Date(),
                source: source
            )
            if let data = try? JSONEncoder().encode(model) {
                try? data.write(to: Self.markerURL, options: [.atomic, .completeFileProtection])
            }
            UserDefaults.standard.set(false, forKey: "downloadStarted")
            installed = model
            state = .ready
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

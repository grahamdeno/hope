import Foundation
import Observation
import HopeCore

/// The chat models kept in his private hope-models release (`PrivateReleases.chatTag`): two 8B
/// alternatives to compare with the current one, and the 1B draft model for faster replies. Each is
/// downloaded part by part with the built-in read-only token, every part and the joined file are
/// checked against the SHA-256s compiled into the app, and nothing is uploaded.
@MainActor
@Observable
final class HostedModelStore {
    enum State: Equatable {
        case missing
        case downloading(Double)
        case checking
        case ready
        case failed(String)
    }

    private(set) var states: [String: State] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    /// The chat model she runs on. Lexi unless he picks another one that's downloaded.
    var choice: ChatModelChoice {
        didSet { UserDefaults.standard.set(choice.rawValue, forKey: "chatModelChoice") }
    }
    /// Speculative decoding with the draft model (default on; it only loads when memory allows).
    var fasterReplies: Bool {
        didSet { UserDefaults.standard.set(fasterReplies, forKey: "fasterReplies") }
    }

    init() {
        choice = UserDefaults.standard.string(forKey: "chatModelChoice").flatMap(ChatModelChoice.init(rawValue:)) ?? .lexi
        fasterReplies = UserDefaults.standard.object(forKey: "fasterReplies") as? Bool ?? true
        for model in HostedCatalog.all { states[model.id] = Self.isReady(model) ? .ready : .missing }
    }

    nonisolated static var root: URL {
        let url = Storage.directory.appending(path: "Models/hosted", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        Storage.protectModel(url)
        return url
    }

    nonisolated static func url(_ model: HostedModel) -> URL { root.appending(path: model.fileName) }
    nonisolated private static func marker(_ model: HostedModel) -> URL { root.appending(path: ".ok-" + model.id) }

    nonisolated static func isReady(_ model: HostedModel) -> Bool {
        FileManager.default.fileExists(atPath: url(model).path) && FileManager.default.fileExists(atPath: marker(model).path)
    }

    func state(_ model: HostedModel) -> State { states[model.id] ?? .missing }

    /// The file for his chosen model, when it's a hosted one and downloaded.
    var chosenURL: URL? {
        guard let hosted = choice.hosted, Self.isReady(hosted) else { return nil }
        return Self.url(hosted)
    }

    var draftURL: URL? {
        fasterReplies && Self.isReady(HostedCatalog.draft) ? Self.url(HostedCatalog.draft) : nil
    }

    /// Starts the draft download when he turns on Faster replies in Settings. Never on its own at
    /// launch (build 14 did, next to the loaded chat model, and the phone ran out of memory).
    func fetchDraftIfNeeded() {
        guard fasterReplies, state(HostedCatalog.draft) == .missing else { return }
        download(HostedCatalog.draft)
    }

    func download(_ model: HostedModel) {
        guard tasks[model.id] == nil else { return }
        ModelsTokenSeed.seedKeychainIfNeeded()
        guard let token = PrivateModelToken.read() else {
            states[model.id] = .failed("The private model token is missing from this build.")
            return
        }
        states[model.id] = .downloading(0)
        tasks[model.id] = Task { [weak self] in
            do {
                try await Self.run(model, token: token) { fraction in
                    Task { @MainActor [weak self] in
                        if case .downloading = self?.states[model.id] { self?.states[model.id] = .downloading(fraction) }
                    }
                }
                self?.states[model.id] = .ready
            } catch is CancellationError {
                self?.states[model.id] = .missing
            } catch {
                self?.states[model.id] = .failed(error.localizedDescription)
            }
            self?.tasks[model.id] = nil
        }
    }

    func cancel(_ model: HostedModel) {
        tasks[model.id]?.cancel()
    }

    func remove(_ model: HostedModel) {
        tasks[model.id]?.cancel()
        try? FileManager.default.removeItem(at: Self.url(model))
        try? FileManager.default.removeItem(at: Self.marker(model))
        states[model.id] = .missing
        if choice.hosted == model { choice = .lexi }
    }

    enum HostedError: LocalizedError {
        case partSize(String), wholeFile, space(Int64)
        var errorDescription: String? {
            switch self {
            case .space(let need): "Not enough free space: this needs about \(ByteCountFormatter.string(fromByteCount: need, countStyle: .file)) free. Free some space and try again."
            case .partSize(let name): "\(name) came down the wrong size. Try again."
            case .wholeFile: "The joined file didn't match its checksum. Try again."
            }
        }
    }

    /// Fetches each part (checked), appends it to the file, then checks the whole file.
    nonisolated private static func run(_ model: HostedModel, token: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        // The parts and the joined file are on disk together for a moment, plus a margin.
        let need = model.size + (model.parts.count > 1 ? model.size : 0) + (1 << 30)
        guard PrivateModelInstaller.freeSpace >= need else { throw HostedError.space(need) }
        let installer = PrivateModelInstaller(repo: PrivateReleases.repo, token: token)
        let assets = try await installer.assets(tag: PrivateReleases.chatTag)
        let target = url(model)
        let staging = root.appending(path: model.fileName + ".joining")
        try? FileManager.default.removeItem(at: staging)
        FileManager.default.createFile(atPath: staging.path, contents: nil)
        let total = Double(model.size)
        var done: Int64 = 0
        for part in model.parts {
            try Task.checkCancellation()
            let partURL = root.appending(path: part.asset + ".part")
            let base = done
            let file = PrivateModelManifest.File.make(asset: part.asset, path: part.asset, size: part.size, sha256: part.sha256)
            try await installer.fetch(file, assets: assets, to: partURL) { written in progress(Double(base + written) / total) }
            let size = (try? FileManager.default.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? -1
            guard size == part.size else { throw HostedError.partSize(part.asset) }
            let out = try FileHandle(forWritingTo: staging)
            try out.seekToEnd()
            let input = try FileHandle(forReadingFrom: partURL)
            // Chunk by chunk, each freed before the next (see PrivateModelInstaller.sha256).
            while true {
                let chunk: Data? = try autoreleasepool { try input.read(upToCount: 8 << 20) }
                guard let chunk, !chunk.isEmpty else { break }
                try out.write(contentsOf: chunk)
            }
            try input.close()
            try out.close()
            try? FileManager.default.removeItem(at: partURL)
            done += part.size
        }
        progress(1)
        guard try PrivateModelInstaller.sha256(of: staging) == model.sha256 else {
            try? FileManager.default.removeItem(at: staging)
            throw HostedError.wholeFile
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: staging, to: target)
        Storage.protectModel(target)
        FileManager.default.createFile(atPath: marker(model).path, contents: Data())
    }
}

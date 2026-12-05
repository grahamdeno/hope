import Foundation
import CryptoKit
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

    /// The chat model she runs on. Wren unless he picks another one that's downloaded.
    var choice: ChatModelChoice {
        didSet {
            UserDefaults.standard.set(choice.rawValue, forKey: "chatModelChoice")
            // The model guide checks "loaded" and "test reply" only after this switch.
            if choice != oldValue, let file = choice.hosted?.fileName { ModelProof.mark(.chatSwitched, file) }
        }
    }
    /// Speculative decoding with the draft model (default on; it only loads when memory allows).
    var fasterReplies: Bool {
        didSet { UserDefaults.standard.set(fasterReplies, forKey: "fasterReplies") }
    }

    init() {
        // Lunaris was the default from the Dec 1 judge baseline; Wren replaces it (Dec 2 pass-3 judge, 9.6).
        let stored = UserDefaults.standard.string(forKey: "chatModelChoice").flatMap(ChatModelChoice.init(rawValue:))
        // Use a local value: reading `choice` here fails to compile, because `fasterReplies`
        // is not initialized yet (build 25, HostedModels.swift).
        // Wren (Lunaris + her LoRA) is the default from build 30: applied once, over Lexi or Lunaris
        // (the earlier defaults). An explicit pick of Stheno stays. Until Wren is downloaded and
        // checked, `chosenURL` is nil and she keeps running on the installed model.
        let resolved: ChatModelChoice
        UserDefaults.standard.set(true, forKey: "chatDefaultLunarisApplied")
        if !UserDefaults.standard.bool(forKey: "chatDefaultWrenApplied") {
            UserDefaults.standard.set(true, forKey: "chatDefaultWrenApplied")
            resolved = (stored == nil || stored == .lexi || stored == .lunaris) ? .wren : stored!
            UserDefaults.standard.set(resolved.rawValue, forKey: "chatModelChoice")
        } else {
            resolved = stored ?? .wren
        }
        choice = resolved
        fasterReplies = UserDefaults.standard.object(forKey: "fasterReplies") as? Bool ?? true
        for model in HostedCatalog.all { states[model.id] = Self.isReady(model) ? .ready : .missing }
        // After a relaunch (or the update from build 16, whose downloads could sit at 0%): states
        // start fresh, and a download he started picks up where it stopped.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.resumePending()
        }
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

    /// "Part 1 of 3 · 420 MB of 1.6 GB" while downloading, or why it's paused.
    private(set) var details: [String: String] = [:]
    /// Downloads he started that haven't finished: picked up (where they stopped) when he's back
    /// in the app or after a relaunch. Only ones he started; nothing downloads on its own.
    private var pending: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "hostedPendingDownloads") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "hostedPendingDownloads") }
    }
    private var stoppedInBackground: Set<String> = []
    /// Paused by him on the Jobs screen: not picked up again on its own until he resumes it.
    private var pausedByHim: Set<String> = []

    func detail(_ model: HostedModel) -> String? { details[model.id] }

    /// The same id every launch, for the system's background progress.
    nonisolated static func jobID(_ model: HostedModel) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(("hosted-" + model.id).utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Picks up unfinished downloads he started (app back in front, or a relaunch).
    func resumePending() {
        for model in HostedCatalog.all where pending.contains(model.id) && tasks[model.id] == nil && !pausedByHim.contains(model.id) {
            if Self.isReady(model) { pending.remove(model.id); continue }
            download(model)
        }
    }

    func download(_ model: HostedModel) {
        guard tasks[model.id] == nil else { return }
        ModelsTokenSeed.seedKeychainIfNeeded()
        guard let token = PrivateModelToken.read() else {
            states[model.id] = .failed("The private model token is missing from this build.")
            return
        }
        pending.insert(model.id)
        states[model.id] = .downloading(0)
        details[model.id] = "Starting…"
        let job = Self.jobID(model)
        // Keeps going when he leaves the app or locks the phone (iOS 26 continued processing, with
        // a discreet system banner); if that time runs out it stops cleanly and picks up when he's back.
        BackgroundRender.shared.begin(job: job, work: .download, seed: nil) { [weak self] in
            self?.stoppedInBackground.insert(model.id)
            self?.tasks[model.id]?.cancel()
        }
        pausedByHim.remove(model.id)
        JobCenter.shared.track(job, kind: .download, title: model.displayName,
                               cancel: { [weak self] in self?.pending.remove(model.id); self?.cancel(model) },
                               pause: { [weak self] in self?.pausedByHim.insert(model.id); self?.tasks[model.id]?.cancel() },
                               resume: { [weak self] in self?.download(model) })
        tasks[model.id] = Task { [weak self] in
            var produced = false
            do {
                try await Self.run(model, token: token) { fraction, detail in
                    Task { @MainActor [weak self] in
                        guard let self, case .downloading = self.states[model.id] else { return }
                        self.states[model.id] = .downloading(fraction)
                        self.details[model.id] = detail
                        BackgroundRender.shared.progress(job: job, fraction: fraction)
                        JobCenter.shared.progress(job, fraction, detail: detail)
                    }
                }
                self?.states[model.id] = .ready
                self?.details[model.id] = nil
                self?.pending.remove(model.id)
                produced = true
                // Next step for him (switch to it): the guide comes back if he's working through it.
                ModelGuideCenter.shared.milestone(.chat(model.id))
            } catch is CancellationError {
                if self?.pausedByHim.contains(model.id) == true {
                    self?.states[model.id] = .missing
                    self?.details[model.id] = "Paused. Resume it on the Jobs screen; it carries on from where it stopped."
                } else if self?.stoppedInBackground.remove(model.id) != nil {
                    self?.states[model.id] = .missing
                    self?.details[model.id] = "Paused when you left. It picks up where it stopped when you're back."
                } else {
                    self?.states[model.id] = .missing
                    self?.details[model.id] = nil
                    self?.pending.remove(model.id)
                }
            } catch {
                self?.states[model.id] = .failed(error.localizedDescription)
                self?.details[model.id] = nil
                self?.pending.remove(model.id)
            }
            BackgroundRender.shared.end(job: job, produced: produced, keepQueued: false)
            self?.tasks[model.id] = nil
            if produced {
                JobCenter.shared.finish(job, .done)
            } else if case .failed(let why) = self?.states[model.id] {
                JobCenter.shared.finish(job, .failed, reason: why)
            } else if self?.pending.contains(model.id) == true {
                JobCenter.shared.setAside(job, detail: self?.details[model.id] ?? "Paused")
            } else {
                JobCenter.shared.finish(job, .cancelled, reason: "Stopped.")
            }
        }
    }

    /// He tapped Stop: what came down is kept, so Download picks up from there.
    func cancel(_ model: HostedModel) {
        tasks[model.id]?.cancel()
    }

    /// False for the model she runs on once the setup model is gone: removing it would leave her
    /// with no chat model. Remove-buttons hide (or disable) when this is false.
    func canRemove(_ model: HostedModel) -> Bool {
        !(choice.hosted == model && Self.isReady(model) && !ModelStore.setupModelOnPhone)
    }

    func remove(_ model: HostedModel) {
        guard canRemove(model) else { return }
        tasks[model.id]?.cancel()
        pending.remove(model.id)
        for part in model.parts {
            let partURL = Self.root.appending(path: part.asset + ".part")
            try? FileManager.default.removeItem(at: partURL)
            try? FileManager.default.removeItem(at: partURL.appendingPathExtension("partial"))
        }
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

    /// Fetches each part (checked; a part already down is kept, a partial one picks up where it
    /// stopped), then joins them and checks the whole file. The parts are removed only once the
    /// joined file has passed its check.
    nonisolated private static func run(_ model: HostedModel, token: String,
                                        progress: @escaping @Sendable (Double, String) -> Void) async throws {
        let partURLs = model.parts.map { root.appending(path: $0.asset + ".part") }
        func onDisk(_ url: URL) -> Int64 { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0 }
        let already = zip(model.parts, partURLs).reduce(Int64(0)) { sum, item in
            sum + min(item.0.size, onDisk(item.1) + onDisk(item.1.appendingPathExtension("partial")))
        }
        // What's still to come down, plus the joined file next to the parts, plus a margin.
        let need = (model.size - already) + (model.parts.count > 1 ? model.size : 0) + (1 << 30)
        guard PrivateModelInstaller.freeSpace >= need else { throw HostedError.space(need) }
        let installer = PrivateModelInstaller(repo: PrivateReleases.repo, token: token)
        let assets = try await installer.assets(tag: model.releaseTag)
        let target = url(model)
        let total = Double(model.size)
        var done: Int64 = 0
        for (index, part) in model.parts.enumerated() {
            try Task.checkCancellation()
            let base = done
            let file = PrivateModelManifest.File.make(asset: part.asset, path: part.asset, size: part.size, sha256: part.sha256)
            progress(Double(base) / total, ResumableDownload.detail(part: index + 1, of: model.parts.count, written: 0, size: part.size))
            try await installer.fetch(file, assets: assets, to: partURLs[index]) { written in
                progress(Double(base + written) / total,
                         ResumableDownload.detail(part: index + 1, of: model.parts.count, written: written, size: part.size))
            }
            guard onDisk(partURLs[index]) == part.size else { throw HostedError.partSize(part.asset) }
            done += part.size
        }
        progress(1, "Joining and checking…")
        // A half-joined file from an earlier try (or build 16) is started over.
        let staging = root.appending(path: model.fileName + ".joining")
        try? FileManager.default.removeItem(at: staging)
        FileManager.default.createFile(atPath: staging.path, contents: nil)
        Storage.protectModel(staging)
        let out = try FileHandle(forWritingTo: staging)
        for partURL in partURLs {
            let input = try FileHandle(forReadingFrom: partURL)
            // Chunk by chunk, each freed before the next (see PrivateModelInstaller.sha256).
            while true {
                let chunk: Data? = try autoreleasepool { try input.read(upToCount: 8 << 20) }
                guard let chunk, !chunk.isEmpty else { break }
                try out.write(contentsOf: chunk)
            }
            try input.close()
        }
        try out.close()
        guard try PrivateModelInstaller.sha256(of: staging) == model.sha256 else {
            try? FileManager.default.removeItem(at: staging)
            for partURL in partURLs { try? FileManager.default.removeItem(at: partURL) }
            throw HostedError.wholeFile
        }
        for partURL in partURLs { try? FileManager.default.removeItem(at: partURL) }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: staging, to: target)
        Storage.protectModel(target)
        FileManager.default.createFile(atPath: marker(model).path, contents: Data())
    }
}

import AVFoundation
import ChatterboxCoreML
import CoreML
import Foundation
import HopeCore
import Observation
import UIKit

/// The Chatterbox trial (Graham, 2026-12-07: "Multilingual (emphasis control)"): a more natural reading
/// voice for prepared audio only, Chatterbox Multilingual (Resemble AI, MIT) as the Core ML port in
/// `iliasaz/chatterbox-coreml` (Apache-2.0). Every stage is pinned to the CPU and Neural Engine
/// (`PipelineComputeUnits.neuralEngine`, never the GPU), so it can run with the screen off like Kokoro.
/// Live reading stays on Kokoro. The package's own Hugging Face downloaders are never called (the
/// privacy guard refuses them): the files come down here, once, when he taps Download.
enum ChatterboxVoice {
    static let engineKey = "readingEngineChatterbox"
    static let emphasisKey = "chatterboxEmphasis"
    static let defaultEmphasis: Float = 0.5
    static let emphasisRange: ClosedRange<Float> = 0.25...1.0

    static var emphasis: Float {
        let saved = (UserDefaults.standard.object(forKey: emphasisKey) as? Double).map(Float.init) ?? defaultEmphasis
        return min(emphasisRange.upperBound, max(emphasisRange.lowerBound, saved))
    }

    /// Saved with prepared audio (see `PreparedAudio.prepVoice`): engine, voice and emphasis.
    @MainActor static var voiceTag: String {
        "chatterbox-mtl-\(ChatterboxVoices.current?.tag ?? "none")-e\(Int((emphasis * 100).rounded()))"
    }

    /// A little more lift on exclamations and quoted speech, never past the top of his range.
    static func emphasis(for text: String) -> Float {
        var value = emphasis
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("!") || trimmed.hasSuffix("!\u{201D}") || trimmed.hasSuffix("!\"") { value += 0.2 }
        else if trimmed.first == "\u{201C}" || trimmed.first == "\"" { value += 0.1 }
        return min(emphasisRange.upperBound + 0.2, value)
    }

    static let modelRepo = "iliasaz/chatterbox-multilingual-coreml"
    static let watermarkRepo = "iliasaz/perth-coreml"

    /// The files the runtime needs (the package's multilingual list): the four Core ML packages, the
    /// host tables, the default voice and the tokenizer. Not the voice-cloning encoders.
    static func keep(_ path: String) -> Bool {
        for folder in ["T3LM.mlpackage/", "S3Encoder.mlpackage/", "S3CFM.mlpackage/", "S3Vocoder.mlpackage/"] where path.hasPrefix(folder) {
            return true
        }
        if isCloning(path) { return true }
        if path.hasSuffix(".npy"), !path.contains("/") { return true }
        return ["default-conds.safetensors", "tokenizer.json", "tokenizer_config.json"].contains(path)
    }

    /// The five small voice encoders (about 170 MB) that learn a voice from a short clip (`VoiceCloner`).
    static let cloningModels = ["MatchaMel", "VEMel", "VELSTM", "S3Tokenizer", "CAMPPlus"]
    static func isCloning(_ path: String) -> Bool {
        cloningModels.contains { path.hasPrefix("\($0).mlpackage/") || path.hasPrefix("\($0).mlmodelc/") }
    }
    static func cloningInstalled(in folder: URL) -> Bool {
        cloningModels.allSatisfy { name in
            ["mlpackage", "mlmodelc"].contains { FileManager.default.fileExists(atPath: folder.appending(path: "\(name).\($0)").path) }
        }
    }

    /// Upstream marks every utterance with its inaudible watermark; Hope keeps it.
    static func keepWatermark(_ path: String) -> Bool { path.hasPrefix("PerthEncoder.mlpackage/") }
}

/// The trial's download (about 1.3 GB, once, only when he taps Download) from Hugging Face, at the
/// commit `main` points to when he taps it. Each large file is checked against its SHA-256 from the
/// listing; the commit is kept beside the files.
@MainActor
@Observable
final class ChatterboxStore {
    static let shared = ChatterboxStore()

    enum State: Equatable {
        case missing
        case working(String, Double)
        case ready
        case failed(String)
    }

    private(set) var state: State = .missing
    @ObservationIgnored private var task: Task<Void, Never>?

    nonisolated static var folder: URL { Storage.directory.appending(path: "Models/Chatterbox", directoryHint: .isDirectory) }
    nonisolated static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: PrivateModelInstall.readyMarker).path)
    }

    private init() { state = Self.isInstalled ? .ready : .missing }

    var isWorking: Bool { task != nil }

    var statusText: String {
        switch state {
        case .missing: "Not downloaded (about 1.3 GB, Wi-Fi recommended)."
        case .working(let what, let fraction): "\(what) \(Int(fraction * 100))%"
        case .ready: "Ready."
        case .failed(let reason): "The download didn't finish: \(reason)"
        }
    }

    /// True when the model is here but the voice files from the next build are not (the voice encoders and
    /// the two built-in female voices): Download fetches only those.
    var needsVoiceFiles: Bool {
        Self.isInstalled && (!ChatterboxVoice.cloningInstalled(in: Self.folder) || ChatterboxVoices.presets.contains { !$0.isPresent })
    }

    func download() {
        guard task == nil, !Self.isInstalled || needsVoiceFiles else { return }
        state = .working("Starting…", 0)
        task = Task { [weak self] in
            await self?.install()
            self?.task = nil
        }
    }

    func cancel() { task?.cancel() }

    func remove() {
        guard task == nil else { return }
        ChatterboxEngine.shared.release(reason: "removing Chatterbox")
        try? FileManager.default.removeItem(at: Self.folder)
        UserDefaults.standard.set(false, forKey: ChatterboxVoice.engineKey)
        state = .missing
        AudioPrep.shared.planLibrary()
    }

    struct Listed: Decodable {
        struct LFS: Decodable { let oid: String; let size: Int64 }
        let type: String
        let path: String
        let size: Int64
        let lfs: LFS?
    }

    private struct Revision: Decodable { let sha: String }

    struct Failure: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    private static func getJSON<T: Decodable>(_ type: T.Type, _ url: URL) async throws -> T {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure(text: "Hugging Face answered \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func listing(_ repo: String, sha pinned: String? = nil) async throws -> (sha: String, files: [Listed]) {
        let sha: String
        if let pinned { sha = pinned } else {
            sha = try await getJSON(Revision.self, URL(string: "https://huggingface.co/api/models/\(repo)/revision/main")!).sha
        }
        let files = try await getJSON([Listed].self, URL(string: "https://huggingface.co/api/models/\(repo)/tree/\(sha)?recursive=true")!)
        return (sha, files.filter { $0.type == "file" })
    }

    private static func fileURL(_ repo: String, sha: String, path: String) -> URL? {
        let escaped = path.split(separator: "/").map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
        return URL(string: "https://huggingface.co/\(repo)/resolve/\(sha)/\(escaped.joined(separator: "/"))")
    }

    private func install() async {
        let background = UIApplication.shared.beginBackgroundTask(withName: "chatterbox") {}
        defer { UIApplication.shared.endBackgroundTask(background) }
        do {
            state = .working("Reading the file list…", 0)
            // Topping up an installed model: same commits as the files already here.
            let topUp = Self.isInstalled
            let pinned = topUp ? Self.installedRevisions() : [:]
            let model = try await Self.listing(ChatterboxVoice.modelRepo, sha: pinned[ChatterboxVoice.modelRepo])
            let mark = try await Self.listing(ChatterboxVoice.watermarkRepo, sha: pinned[ChatterboxVoice.watermarkRepo])
            let wanted = model.files.filter { ChatterboxVoice.keep($0.path) }.map { (ChatterboxVoice.modelRepo, model.sha, $0) }
                + mark.files.filter { ChatterboxVoice.keepWatermark($0.path) }.map { (ChatterboxVoice.watermarkRepo, mark.sha, $0) }
            guard wanted.contains(where: { $0.2.path == "default-conds.safetensors" }),
                  wanted.contains(where: { $0.2.path.hasPrefix("T3LM.mlpackage/") }) else {
                throw Failure(text: "The model's file list is missing parts.")
            }
            let totalBytes = wanted.reduce(Int64(0)) { $0 + $1.2.size }
            guard PrivateModelInstaller.freeSpace > totalBytes * 2 else {
                throw Failure(text: "Not enough free space (it needs about \(ByteCountFormatter.string(fromByteCount: totalBytes * 2, countStyle: .file))).")
            }
            let root = Self.folder.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            Storage.protectModel(root)
            let building = topUp ? Self.folder : root.appending(path: "building-chatterbox", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: building, withIntermediateDirectories: true)
            let total = Double(max(1, totalBytes))
            var done: Int64 = 0
            for (repo, sha, file) in wanted {
                try Task.checkCancellation()
                let target = building.appending(path: file.path)
                let base = done
                done += file.size
                if let lfs = file.lfs, FileManager.default.fileExists(atPath: target.path),
                   (try? PrivateModelInstaller.sha256(of: target)) == lfs.oid { continue }
                if file.lfs == nil, let size = try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64, size == file.size { continue }
                guard let url = Self.fileURL(repo, sha: sha, path: file.path) else { throw Failure(text: "Bad file name \(file.path).") }
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let partial = target.appendingPathExtension("partial")
                state = .working("Downloading Chatterbox…", Double(base) / total)
                var lastError: Error = Failure(text: "\(file.path) didn't come down.")
                var fetched = false
                for _ in 0..<ResumableDownload.attempts {
                    try Task.checkCancellation()
                    do {
                        try await RangedFetch.run(url: url, into: partial, size: file.size) { [weak self] written in
                            Task { @MainActor [weak self] in
                                guard let self, case .working = self.state else { return }
                                self.state = .working("Downloading Chatterbox…", min(0.999, Double(base + written) / total))
                            }
                        }
                        fetched = true
                        break
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastError = error
                    }
                    try await Task.sleep(for: .seconds(3))
                }
                guard fetched else { throw lastError }
                if let lfs = file.lfs {
                    guard try PrivateModelInstaller.sha256(of: partial) == lfs.oid else {
                        try? FileManager.default.removeItem(at: partial)
                        throw Failure(text: "\(file.path) didn't match its checksum.")
                    }
                }
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: partial, to: target)
            }
            try await fetchPresets(into: building)
            if !topUp {
                try Data("\(ChatterboxVoice.modelRepo) \(model.sha)\n\(ChatterboxVoice.watermarkRepo) \(mark.sha)\n".utf8)
                    .write(to: building.appending(path: "revision.txt"))
                try Data().write(to: building.appending(path: PrivateModelInstall.readyMarker))
                try? FileManager.default.removeItem(at: Self.folder)
                try FileManager.default.moveItem(at: building, to: Self.folder)
            }
            Storage.protectModel(Self.folder)
            VoiceModelStore.readableWhileLocked(Self.folder)
            EngineLog.add("Chatterbox installed (\(wanted.count) files, \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)), commit \(model.sha.prefix(7)))")
            state = .ready
        } catch is CancellationError {
            state = Self.isInstalled ? .ready : .missing
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// The commits the installed files came from (revision.txt: "repo sha" per line).
    private static func installedRevisions() -> [String: String] {
        guard let text = try? String(contentsOf: folder.appending(path: "revision.txt"), encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ")
            if parts.count == 2 { out[String(parts[0])] = String(parts[1]) }
        }
        return out
    }

    /// The two built-in female voices: tiny voice files from the pinned package commit on GitHub,
    /// each checked against its size and SHA-256.
    private func fetchPresets(into folder: URL) async throws {
        let voices = folder.appending(path: "voices", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: voices, withIntermediateDirectories: true)
        for preset in ChatterboxVoices.presets {
            let target = voices.appending(path: preset.file)
            if FileManager.default.fileExists(atPath: target.path), (try? PrivateModelInstaller.sha256(of: target)) == preset.sha256 { continue }
            guard let url = URL(string: "https://raw.githubusercontent.com/iliasaz/chatterbox-coreml/\(ChatterboxVoices.presetCommit)/ChatterboxApp/ChatterboxApp/Voices/\(preset.file)") else { continue }
            let partial = target.appendingPathExtension("partial")
            try? FileManager.default.removeItem(at: partial)
            try await RangedFetch.run(url: url, into: partial, size: preset.size) { _ in }
            guard try PrivateModelInstaller.sha256(of: partial) == preset.sha256 else {
                try? FileManager.default.removeItem(at: partial)
                throw Failure(text: "\(preset.file) didn't match its checksum.")
            }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: partial, to: target)
        }
    }
}

/// Which voice Chatterbox reads in (Graham, 2026-12-08: its stock voice sounds male). "Her voice" is
/// learned on the phone from a 20-second clip of her Kokoro reader voice; the two presets are
/// Chatterbox's own anonymous female demo voices (Resemble AI's published demo prompts, built into
/// conds files by the package, MIT).
@MainActor
enum ChatterboxVoices {
    static let choiceKey = "chatterboxVoice"
    static let presetCommit = "b8288834e783f3a6210757fbaf62f9014220bff9"

    struct Preset {
        let id: String
        let name: String
        let file: String
        let size: Int64
        let sha256: String
        var url: URL { ChatterboxStore.folder.appending(path: "voices/\(file)") }
        var isPresent: Bool { FileManager.default.fileExists(atPath: url.path) }
    }

    /// Every female voice the package ships (Resemble AI's anonymous demo speakers). The non-English ones
    /// read English with their accent. No male voices (his call).
    nonisolated static let presets: [Preset] = [
        Preset(id: "en_f1", name: "American English, clear", file: "en_f1-conds.safetensors", size: 51_194,
               sha256: "49193c14445504f0305b05e609992d823c8d166cc780dac4bc12d8e93efe9b54"),
        Preset(id: "podcast_f", name: "American English, warm (podcast)", file: "female_random_podcast-conds.safetensors", size: 164_767,
               sha256: "65d3b41d4a1557ab7d05b47584dab4476289c783127e4948e2ebd57c67b6a54a"),
        Preset(id: "fr_f1", name: "French accent", file: "fr_f1-conds.safetensors", size: 109_211,
               sha256: "1cbc663a08a31c9673ee3214bb7d2dddabb387de914d7c6a883ec7f0d1f1dde9"),
        Preset(id: "es_f1", name: "Spanish accent", file: "es_f1-conds.safetensors", size: 164_485,
               sha256: "690f390aa5555aa0390bf5362d59c3b78832a7a57a31bbfbaa6e18645b5e2202"),
        Preset(id: "de_f1", name: "German accent", file: "de_f1-conds.safetensors", size: 133_825,
               sha256: "bd676f5160d688d99671eecdf55546b8ba7b84fa50b89a2074b20b20548dad65"),
        Preset(id: "sv_f", name: "Swedish accent", file: "sv_f-conds.safetensors", size: 88_778,
               sha256: "94c469382abfb9a80258ccddee70b6af3a8a981e48024ccb47875e5d139ffe4f"),
        Preset(id: "no_f1", name: "Norwegian accent", file: "no_f1-conds.safetensors", size: 81_328,
               sha256: "906abccc64855e7f327b5c9b42a487716edceb3c6f694286f6b0ad26a3ac59b2"),
        Preset(id: "hi_f1", name: "Hindi accent", file: "hi_f1-conds.safetensors", size: 87_162,
               sha256: "cbb9e00c01fdc2b8bda84233f841315fdbf713e2c038dd1ed068143ccbc6eb5c"),
        Preset(id: "ko_f", name: "Korean accent", file: "ko_f-conds.safetensors", size: 84_886,
               sha256: "204eb74669cea17ff45f0557911c2647dc46da5e3303873c28797a50cd415254"),
        Preset(id: "ms_f", name: "Malay accent", file: "ms_f-conds.safetensors", size: 164_371,
               sha256: "17f4aa510305eacbca2519c7b74df71a125e9baddfdce386b44c20e7f3441678"),
        Preset(id: "zh_f2", name: "Chinese accent", file: "zh_f2-conds.safetensors", size: 51_518,
               sha256: "0c2023506861a554aad2782c867b7145b07f32c77734ffb51b99e9c4bc9cd4f0"),
        Preset(id: "ar_f", name: "Arabic accent", file: "ar_f-conds.safetensors", size: 44_386,
               sha256: "ec66b94eefb6075a96297ce7c4b3868285b52fe5d26d5a0d7e7a3555a97732bd"),
    ]

    enum Choice: Equatable {
        case her(String)      // the Kokoro voice id it was learned from
        case preset(String)

        var tag: String {
            switch self {
            case .her(let kokoro): "her-\(kokoro)"
            case .preset(let id): id
            }
        }
    }

    /// Her learned voice for the current Kokoro reader voice, if made.
    static func herURL(_ kokoro: String) -> URL {
        ChatterboxStore.folder.appending(path: "voices/her-\(kokoro)-conds.safetensors")
    }
    /// Any voice file of his choosing on the phone (read without the main actor for the engine switch).
    nonisolated static var hasFemaleVoice: Bool {
        let voices = ChatterboxStore.folder.appending(path: "voices", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: voices.path)) ?? []
        return names.contains { $0.hasSuffix("-conds.safetensors") }
    }
    static var herIsMade: Bool { FileManager.default.fileExists(atPath: herURL(ReadAloudCenter.shared.readerVoice).path) }

    /// Saved choice: "her" (default) or a preset id. Falls back when its file isn't here. The model's
    /// stock voice is never used (his call: it sounds male); nil = no female voice on the phone yet.
    static var current: Choice? {
        let saved = UserDefaults.standard.string(forKey: choiceKey) ?? "her"
        let kokoro = ReadAloudCenter.shared.readerVoice
        if saved == "her", herIsMade { return .her(kokoro) }
        if saved.hasPrefix("k:") {
            let id = String(saved.dropFirst(2))
            if FileManager.default.fileExists(atPath: herURL(id).path) { return .her(id) }
        }
        if let preset = presets.first(where: { $0.id == saved }), preset.isPresent { return .preset(preset.id) }
        if herIsMade { return .her(kokoro) }
        if let first = presets.first(where: \.isPresent) { return .preset(first.id) }
        return nil
    }

    /// The voice file to read with, if one is here.
    static var currentURL: URL? {
        switch current {
        case .her(let kokoro): herURL(kokoro)
        case .preset(let id): presets.first { $0.id == id }?.url
        case nil: nil
        }
    }
}

/// Makes "Her voice": Kokoro reads a neutral passage in her reader voice (about 20 seconds), then the
/// voice encoders learn it (CPU only, a few seconds). All on the phone; the clip is deleted after.
@MainActor
@Observable
final class HerChatterboxVoice {
    static let shared = HerChatterboxVoice()
    static let passage = "The morning was quiet, and the light came slowly through the curtains. I made a cup of tea and sat by the window, watching the street wake up. A man walked his dog past the bakery, and the first bus of the day rolled by, almost empty. There is something calm about the start of a day, before anyone needs anything. I like to take my time with it, read a few pages, and let my thoughts settle before the world gets loud."

    private(set) var status: String?
    private(set) var busy = false

    /// Learns every installed Kokoro voice, one after another (each about half a minute).
    func makeAll() {
        guard !busy else { return }
        let ids = VoiceModelStore.installedVoices.filter { !FileManager.default.fileExists(atPath: ChatterboxVoices.herURL($0).path) }
        guard !ids.isEmpty else { status = "All her Kokoro voices are already learned."; return }
        Task {
            for (index, id) in ids.enumerated() {
                status = "Voice \(index + 1) of \(ids.count)…"
                guard await run(kokoro: id, select: false) else { return }
            }
            status = "Done: \(ids.count) voices learned. Pick one under Voice."
        }
    }

    func make() {
        guard !busy else { return }
        Task { _ = await run(kokoro: ReadAloudCenter.shared.readerVoice, select: true) }
    }

    @discardableResult
    private func run(kokoro: String, select: Bool) async -> Bool {
        guard !busy, ChatterboxStore.isInstalled, VoiceModelStore.isInstalled else { return false }
        guard ChatterboxVoice.cloningInstalled(in: ChatterboxStore.folder) else {
            status = "Tap Download voice files first."
            return false
        }
        busy = true
        defer { busy = false }
        let name = HerVoice.option(kokoro).name
        if select { status = "Kokoro is reading the sample as \(name)…" }
        do {
            let began = Date()
            while ImageEngine.shared.activity.isBusy || !VoiceGate.shared.tryBeginVoice(stop: {}) {
                if Date().timeIntervalSince(began) > 30 { status = "Busy with a photo or her reply. Try again in a moment."; return false }
                try? await Task.sleep(for: .milliseconds(500))
            }
            let clip = FileManager.default.temporaryDirectory.appending(path: "her-voice-clip.caf")
            let out = ChatterboxVoices.herURL(kokoro)
            do {
                ChatterboxEngine.shared.release(reason: "making her voice")
                let samples = try await KokoroRenderer().render(Self.passage, voice: kokoro, speed: 1.0)
                try ChatterboxSample.writeCAF(samples, sampleRate: 24_000, to: clip)
                VoiceCenter.shared.dropKokoroForChatterbox()
                if select { status = "Learning \(name)…" }
                let folder = ChatterboxStore.folder
                try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                try await Task.detached(priority: .userInitiated) {
                    setenv("CHATTERBOX_VC_CU", "cpu", 1)
                    let cloner = try await VoiceCloner(modelDirectory: folder)
                    try cloner.cloneVoice(from: clip, to: out)
                }.value
                VoiceGate.shared.endVoice()
                try? FileManager.default.removeItem(at: clip)
                Storage.protectModel(out)
                EngineLog.add("Chatterbox learned \(kokoro) (\(String(format: "%.1f", Double(samples.count) / 24_000))s clip)")
                if select {
                    UserDefaults.standard.set("her", forKey: ChatterboxVoices.choiceKey)
                    status = "Done. Chatterbox now reads in her voice. Play a sample to hear it."
                    AudioPrep.shared.planLibrary()
                }
                return true
            } catch {
                VoiceGate.shared.endVoice()
                try? FileManager.default.removeItem(at: clip)
                status = "It didn't work: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                EngineLog.add("making a Chatterbox voice from \(kokoro) failed: \(error)")
                return false
            }
        }
    }
}

/// Holds the loaded Chatterbox model (one voice model in memory at a time: Kokoro is let go first).
/// Let go by the same rules as her voice (`VoiceCenter.releaseModel`: before every photo, after a
/// minute and a half unused, on a memory warning).
@MainActor
final class ChatterboxEngine {
    static let shared = ChatterboxEngine()
    private var model: ChatterboxCoreMLModel?
    private init() {}

    var isLoaded: Bool { model != nil }

    func release(reason: String) {
        guard model != nil else { return }
        model = nil
        EngineLog.add("Chatterbox let go: \(reason)")
    }

    func loaded() async throws -> ChatterboxCoreMLModel {
        if let model { return model }
        guard ChatterboxStore.isInstalled else { throw ChatterboxStore.Failure(text: "Download Chatterbox first (Settings > Her voice).") }
        VoiceCenter.shared.dropKokoroForChatterbox()
        let began = Date()
        let folder = ChatterboxStore.folder
        let units = PipelineComputeUnits.neuralEngine
        // The watermark encoder came down beside the model, so the package loads it from this folder
        // (nil = its own watermark from the model folder). Without it, no watermark rather than a fetch.
        let hasEncoder = FileManager.default.fileExists(atPath: folder.appending(path: "PerthEncoder.mlpackage").path)
        let mark: AudioWatermarking? = hasEncoder ? nil : NoWatermark()
        let loaded = try await ChatterboxCoreMLModel.load(from: folder, watermarker: mark, computeUnits: units)
        // Its compiled copies live in Application Support; keep them readable with the screen locked.
        for name in ["com.chatterbox.coreml", "com.perth.coreml"] {
            let compiled = URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory)
            Storage.protectModel(compiled)
            VoiceModelStore.readableWhileLocked(compiled)
        }
        EngineLog.add("Chatterbox loaded in \(String(format: "%.1f", Date().timeIntervalSince(began)))s")
        model = loaded
        return loaded
    }
}

/// Prepared audio with Chatterbox: English, the model's own default voice, his emphasis setting
/// (a little more on exclamations and quoted speech). Speed is Kokoro's setting and is not used here.
struct ChatterboxRenderer: SpeechRenderer {
    let id = "chatterbox-mtl"
    let sampleRate: Double = 24_000

    @MainActor func render(_ text: String, voice: String, speed: Float) async throws -> [Float] {
        guard let voiceFile = ChatterboxVoices.currentURL else {
            throw ChatterboxStore.Failure(text: "Download Chatterbox's voice files first (Settings > Her voice).")
        }
        let model = try await ChatterboxEngine.shared.loaded()
        let options = GenerationOptions.multilingual(language: "en", exaggeration: ChatterboxVoice.emphasis(for: text))
        let began = Date()
        var samples: [Float] = []
        for try await chunk in model.generateStream(text, voice: voiceFile, options: options) {
            samples.append(contentsOf: chunk.samples)
        }
        ChatterboxStats.add(audio: Double(samples.count) / sampleRate, took: Date().timeIntervalSince(began))
        return samples
    }
}

/// Speed of the trial on his phone (seconds of speech per second of work), shown in Settings and the log.
@MainActor
enum ChatterboxStats {
    private(set) static var audio: Double = UserDefaults.standard.double(forKey: "chatterboxStatsAudio")
    private(set) static var took: Double = UserDefaults.standard.double(forKey: "chatterboxStatsTook")

    static func add(audio seconds: Double, took work: Double) {
        audio += seconds
        took += work
        UserDefaults.standard.set(audio, forKey: "chatterboxStatsAudio")
        UserDefaults.standard.set(took, forKey: "chatterboxStatsTook")
        EngineLog.add(String(format: "Chatterbox line: %.1fs of speech in %.1fs (heat %@)", seconds, work, "\(ModelStore.currentHeat)"))
    }

    static var summary: String? {
        guard audio > 0, took > 0 else { return nil }
        let pace = audio / took
        let hour = 3600 / pace / 60
        return String(format: "So far: %.0f min of speech in %.0f min (%.2f× real time, about %.0f min of work per hour of audio).",
                      audio / 60, took / 60, pace, hour)
    }

    static func reset() {
        audio = 0
        took = 0
        UserDefaults.standard.removeObject(forKey: "chatterboxStatsAudio")
        UserDefaults.standard.removeObject(forKey: "chatterboxStatsTook")
    }
}

/// "Play a sample": one neutral passage in Chatterbox, then the same in Kokoro, for an A/B by ear.
@MainActor
@Observable
final class ChatterboxSample {
    static let shared = ChatterboxSample()
    static let passage = "The rain had stopped by the time she reached the station. She stood under the clock for a moment, listening to the last of the water running down the gutters, and smiled. It was going to be a good evening."

    private(set) var status: String?
    private(set) var busy = false
    @ObservationIgnored private var player: AVAudioPlayer?

    nonisolated static func writeCAF(_ samples: [Float], sampleRate: Double, to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, samples.count))) else {
            throw ChatterboxStore.Failure(text: "Couldn't hold the audio.")
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    func play(chatterbox: Bool) {
        guard !busy else { return }
        busy = true
        status = chatterbox ? "Chatterbox is reading it (the first time loads the model, up to a minute or two)…" : "Kokoro is reading it…"
        Task {
            defer { busy = false }
            let began = Date()
            while ImageEngine.shared.activity.isBusy || !VoiceGate.shared.tryBeginVoice(stop: {}) {
                if Date().timeIntervalSince(began) > 30 { status = "Busy with a photo or her reply. Try again in a moment."; return }
                try? await Task.sleep(for: .milliseconds(500))
            }
            let renderer: any SpeechRenderer = chatterbox ? ChatterboxRenderer() : KokoroRenderer()
            let start = Date()
            do {
                let samples = try await renderer.render(Self.passage, voice: ReadAloudCenter.shared.readerVoice, speed: VoiceCenter.shared.speed)
                VoiceGate.shared.endVoice()
                let took = Date().timeIntervalSince(start)
                let url = FileManager.default.temporaryDirectory.appending(path: "voice-sample.caf")
                try Self.writeCAF(samples, sampleRate: renderer.sampleRate, to: url)
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                try? AVAudioSession.sharedInstance().setActive(true)
                player = try AVAudioPlayer(contentsOf: url)
                player?.play()
                status = String(format: "%@: %.1fs of speech made in %.1fs.", chatterbox ? "Chatterbox" : "Kokoro",
                                Double(samples.count) / renderer.sampleRate, took)
                VoiceCenter.shared.scheduleIdleRelease()
            } catch {
                VoiceGate.shared.endVoice()
                status = "It didn't work: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                EngineLog.add("voice sample failed: \(error)")
            }
        }
    }
}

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

    /// Saved with prepared audio (see `PreparedAudio.prepVoice`).
    static var voiceTag: String { "chatterbox-mtl-default-e\(Int((emphasis * 100).rounded()))" }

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
        if path.hasSuffix(".npy"), !path.contains("/") { return true }
        return ["default-conds.safetensors", "tokenizer.json", "tokenizer_config.json"].contains(path)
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

    func download() {
        guard task == nil, !Self.isInstalled else { return }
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

    private static func listing(_ repo: String) async throws -> (sha: String, files: [Listed]) {
        let sha = try await getJSON(Revision.self, URL(string: "https://huggingface.co/api/models/\(repo)/revision/main")!).sha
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
            let model = try await Self.listing(ChatterboxVoice.modelRepo)
            let mark = try await Self.listing(ChatterboxVoice.watermarkRepo)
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
            let building = root.appending(path: "building-chatterbox", directoryHint: .isDirectory)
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
            try Data("\(ChatterboxVoice.modelRepo) \(model.sha)\n\(ChatterboxVoice.watermarkRepo) \(mark.sha)\n".utf8)
                .write(to: building.appending(path: "revision.txt"))
            try Data().write(to: building.appending(path: PrivateModelInstall.readyMarker))
            try? FileManager.default.removeItem(at: Self.folder)
            try FileManager.default.moveItem(at: building, to: Self.folder)
            Storage.protectModel(Self.folder)
            VoiceModelStore.readableWhileLocked(Self.folder)
            EngineLog.add("Chatterbox installed (\(wanted.count) files, \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)), commit \(model.sha.prefix(7)))")
            state = .ready
        } catch is CancellationError {
            state = .missing
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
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
        let model = try await ChatterboxEngine.shared.loaded()
        let options = GenerationOptions.multilingual(language: "en", exaggeration: ChatterboxVoice.emphasis(for: text))
        let began = Date()
        var samples: [Float] = []
        for try await chunk in model.generateStream(text, options: options) {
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
                try? FileManager.default.removeItem(at: url)
                guard let format = AVAudioFormat(standardFormatWithSampleRate: renderer.sampleRate, channels: 1),
                      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
                buffer.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
                do {
                    let file = try AVAudioFile(forWriting: url, settings: format.settings)
                    try file.write(from: buffer)
                }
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

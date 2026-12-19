import AVFoundation
import BackgroundTasks
import Foundation
import HopeCore
import KokoroTTS
import Observation
import SwiftData
import UIKit

/// Makes speech for read-aloud. Kokoro does it today; a stronger voice (Chatterbox) or a Mac at home
/// can take its place later by giving the same answer: mono samples at `sampleRate`.
protocol SpeechRenderer {
    /// Saved with prepared audio, so a different engine's files are made again.
    var id: String { get }
    var sampleRate: Double { get }
    @MainActor func render(_ text: String, voice: String, speed: Float) async throws -> [Float]
}

/// Her Kokoro voice (CPU and Neural Engine only, MLX on the CPU; see `VoiceCenter`).
struct KokoroRenderer: SpeechRenderer {
    let id = "kokoro"
    let sampleRate: Double = 24_000

    @MainActor func render(_ text: String, voice: String, speed: Float) async throws -> [Float] {
        let tts = try await VoiceCenter.shared.speechModel()
        let audio = try await VoiceMLX.onCPU {
            try await tts.synthesize(text, voice: KokoroVoiceID(voice), options: KokoroSynthesisOptions(speed: speed))
        }
        return audio.samples
    }
}

/// Read-aloud audio made ahead (Graham, 2026-12-07): while the phone charges (screen off, or in
/// Night mode), her reading of a book or story is made and saved, so playing it later needs no model
/// and doesn't heat the phone. Saved as speech-quality AAC (about 18 MB an hour), in parts of about
/// five minutes, so a part is ready to play as soon as it's made; anything not made yet is read live.
/// Kept in Application Support/Hope/Voice/Prepared, readable after the first unlock (it plays with
/// the screen locked), never backed up or shared.
enum PreparedAudio {
    static let bitRate = 40_000
    static let version = 1

    struct Section: Codable, Equatable {
        var lower: Int
        var upper: Int
        /// The file's name once made.
        var file: String?
        /// Samples of speech per line, in order.
        var frames: [Int] = []
        var bytes: Int64 = 0

        var lines: Range<Int> { lower..<upper }
        var isReady: Bool { file != nil && frames.count == upper - lower }
    }

    struct Manifest: Codable, Equatable {
        var version: Int
        var storyID: UUID
        var fingerprint: String
        var renderer: String
        var voice: String
        var speed: Float
        var sampleRate: Double
        var lines: [ReadingScript.Line]
        var sections: [Section]
        /// The line to start making from (where he was).
        var startLine: Int
        var createdAt: Date
        var lastPlayedAt: Date?

        var readySections: Int { sections.filter(\.isReady).count }
        var isComplete: Bool { sections.allSatisfy(\.isReady) }
        var bytes: Int64 { sections.reduce(0) { $0 + $1.bytes } }

        /// Where line `index` is: its section's file and its first sample and length.
        func spot(of index: Int) -> (file: String, start: Int, frames: Int)? {
            guard let section = sections.first(where: { $0.lines.contains(index) }), section.isReady, let file = section.file else { return nil }
            let n = index - section.lower
            return (file, section.frames[..<n].reduce(0, +), section.frames[n])
        }

        func seconds(of index: Int) -> Double? {
            spot(of: index).map { Double($0.frames) / sampleRate }
        }
    }

    // MARK: Files

    static var root: URL {
        let url = Storage.directory.appending(path: "Voice/Prepared", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                     attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        Storage.protectModel(url)
        return url
    }

    static func folder(_ id: UUID) -> URL { root.appending(path: id.uuidString, directoryHint: .isDirectory) }

    static func load(_ id: UUID) -> Manifest? {
        guard let data = try? Data(contentsOf: folder(id).appending(path: "manifest.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.version == version else { return nil }
        return manifest
    }

    static func save(_ manifest: Manifest) {
        let dir = folder(manifest.storyID)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        Storage.protectModel(dir)
        guard let data = try? JSONEncoder().encode(manifest) else { return }
        let url = dir.appending(path: "manifest.json")
        try? data.write(to: url, options: [.atomic])
        Storage.protectModel(url)
    }

    static func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }

    static func allIDs() -> [UUID] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return items.compactMap(UUID.init(uuidString:))
    }

    /// Everything prepared, in bytes.
    static func totalBytes() -> Int64 {
        let manager = FileManager.default
        guard let items = manager.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in items {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    // MARK: Matching a story

    /// His "Say it like" list (Settings > Her voice).
    static var sayLike: [ReadingScript.SayLike] {
        guard let data = UserDefaults.standard.data(forKey: "readingSayLike"),
              let list = try? JSONDecoder().decode([ReadingScript.SayLike].self, from: data) else { return [] }
        return list
    }

    /// Which engine makes prepared audio: Chatterbox reading as Nicole (his pick, 2026-12-08) once it's
    /// downloaded and her voice file is made, Kokoro until then. Live reading stays on Kokoro either way.
    static var useChatterbox: Bool {
        ChatterboxStore.isInstalled && ChatterboxVoices.hasFemaleVoice
    }

    @MainActor static var renderer: any SpeechRenderer {
        useChatterbox ? ChatterboxRenderer() : KokoroRenderer()
    }

    /// The voice saved with prepared audio. For Chatterbox it names the engine and its emphasis, so a
    /// change of engine or emphasis makes the audio again (and Kokoro's files never pass for it).
    @MainActor static var prepVoice: String {
        useChatterbox ? ChatterboxVoice.voiceTag : ReadAloudCenter.shared.readerVoice
    }

    /// Ready to make audio with the engine in use.
    static var engineInstalled: Bool { useChatterbox || VoiceModelStore.isInstalled }

    static func fingerprint(title: String, body: String, voice: String, speed: Float) -> String {
        ReadingScript.fingerprint(title: title, body: body, sayLike: sayLike, voice: voice, speed: speed)
    }

    /// The prepared audio for this text, voice and speed, if any part of it is ready.
    static func usable(storyID: UUID, title: String, body: String, voice: String, speed: Float) -> Manifest? {
        guard let manifest = load(storyID), manifest.readySections > 0,
              manifest.fingerprint == fingerprint(title: title, body: body, voice: voice, speed: speed) else { return nil }
        return manifest
    }

    // MARK: Audio

    /// One line's speech from its file.
    static func buffer(_ manifest: Manifest, line: Int) -> AVAudioPCMBuffer? {
        guard let spot = manifest.spot(of: line), spot.frames > 0 else { return nil }
        let url = folder(manifest.storyID).appending(path: spot.file)
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              file.processingFormat.sampleRate == manifest.sampleRate, file.processingFormat.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(spot.frames)) else { return nil }
        file.framePosition = AVAudioFramePosition(spot.start)
        do { try file.read(into: buffer, frameCount: AVAudioFrameCount(spot.frames)) } catch { return nil }
        return buffer.frameLength > 0 ? buffer : nil
    }

    /// Writes `samples` as AAC to `url` (through a temporary file, so a part cut off midway is never kept).
    static func write(_ samples: [Float], sampleRate: Double, to url: URL) throws -> Int64 {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else {
            throw PrepFailure(text: "no audio format")
        }
        let temp = url.deletingLastPathComponent().appending(path: "writing-" + url.lastPathComponent)
        try? FileManager.default.removeItem(at: temp)
        var settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: bitRate]
        do {
            try writeFile(samples, format: format, settings: settings, to: temp)
        } catch {
            settings[AVEncoderBitRateKey] = nil
            try? FileManager.default.removeItem(at: temp)
            try writeFile(samples, format: format, settings: settings, to: temp)
        }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: temp, to: url)
        Storage.protectModel(url)
        return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    private static func writeFile(_ samples: [Float], format: AVAudioFormat, settings: [String: Any], to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = 32_768
        var at = 0
        while at < samples.count {
            let n = min(chunk, samples.count - at)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
                  let channel = buffer.floatChannelData?[0] else { throw PrepFailure(text: "no buffer") }
            samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress! + at, count: n) }
            buffer.frameLength = AVAudioFrameCount(n)
            try file.write(from: buffer)
            at += n
        }
    }

    struct PrepFailure: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }
}

/// Makes the prepared audio: only on the charger, only while the phone is cool, never beside her
/// chat model or a photo (`VoiceGate`). Runs in Night mode (Hope in front, screen dimmed), in a
/// background window iOS gives on the charger with the screen off, or at once when he taps Prepare now.
@MainActor
@Observable
final class AudioPrep {
    static let shared = AudioPrep()
    static let taskIdentifier = "com.grahamdeno.hope.prepare-audio"
    private static let queueKey = "audioPrepQueue"

    private(set) var running: UUID?
    /// Sections made in the story being made now (for the progress line).
    private(set) var progress: (done: Int, total: Int)?
    private(set) var note: String?
    /// Bumped when anything changes, so screens showing the state refresh.
    private(set) var revision = 0

    @ObservationIgnored private var task: Task<Void, Never>?
    private var renderer: any SpeechRenderer { PreparedAudio.renderer }
    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private var planning: Task<Void, Never>?

    private init() {}

    // MARK: Her whole library (his choice: he never knows what he'll listen to)

    /// Prepare her whole library on the charger, not only what he picks. On by default.
    var wholeLibrary: Bool = (UserDefaults.standard.object(forKey: "audioPrepWholeLibrary") as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(wholeLibrary, forKey: "audioPrepWholeLibrary")
            planLibrary()
        }
    }

    /// The most prepared audio kept; the least recently played goes first past it.
    var capBytes: Int64 = (UserDefaults.standard.object(forKey: "audioPrepCapBytes") as? Int64) ?? AudioPrepPlan.defaultCap {
        didSet {
            UserDefaults.standard.set(capBytes, forKey: "audioPrepCapBytes")
            planLibrary()
        }
    }

    func attach(container: ModelContainer) {
        self.container = container
    }

    /// Plans her library in order (books in progress, then the newest) up to the storage cap, and
    /// lets go of audio for books no longer on her shelf. Runs as he leaves Hope (the store is open
    /// then; it isn't readable once the phone locks), so the charger window has its list.
    func planLibrary() {
        guard planning == nil, let container else { return }
        let context = ModelContext(container)
        let stories = (try? context.fetch(FetchDescriptor<LiteratureStory>())) ?? []
        let ids = Set(stories.map(\.id))
        for id in PreparedAudio.allIDs() where !ids.contains(id) { PreparedAudio.remove(id) }
        queue = queue.filter { ids.contains($0) }
        guard wholeLibrary, PreparedAudio.engineInstalled else { revision += 1; return }
        let ordered = AudioPrepPlan.order(stories.map {
            AudioPrepPlan.Item(id: $0.id, createdAt: $0.createdAt, readParagraph: $0.readParagraph, lastOpenedAt: $0.lastOpenedAt)
        })
        let byID = Dictionary(stories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let snapshots = ordered.compactMap { id -> AudioPrepPlan.Snapshot? in
            guard let story = byID[id] else { return nil }
            return AudioPrepPlan.Snapshot(id: id, title: story.title, body: story.body, readParagraph: story.readParagraph)
        }
        let voice = PreparedAudio.prepVoice
        let speed = VoiceCenter.shared.speed
        let sayLike = PreparedAudio.sayLike
        let cap = capBytes
        let rendererID = renderer.id
        let rate = renderer.sampleRate
        let background = UIApplication.shared.beginBackgroundTask(withName: "audio-plan") {}
        planning = Task { [weak self] in
            let planned = await Task.detached(priority: .utility) {
                AudioPrep.planInBackground(snapshots, voice: voice, speed: speed, sayLike: sayLike, cap: cap,
                                           renderer: rendererID, sampleRate: rate)
            }.value
            UIApplication.shared.endBackgroundTask(background)
            guard let self else { return }
            // What he picked himself first, then her library in order.
            var list = self.queue
            for id in planned where !list.contains(id) { list.append(id) }
            self.queue = list
            self.planning = nil
            self.revision += 1
            AudioPrep.schedule()
        }
    }

    /// Writes manifests for the stories in `snapshots` (in order) until their estimated size reaches
    /// `cap`; returns the ones still to be made.
    nonisolated private static func planInBackground(_ snapshots: [AudioPrepPlan.Snapshot], voice: String, speed: Float,
                                                     sayLike: [ReadingScript.SayLike], cap: Int64,
                                                     renderer: String, sampleRate: Double) -> [UUID] {
        var budget = cap
        var out: [UUID] = []
        for snap in snapshots {
            let print = ReadingScript.fingerprint(title: snap.title, body: snap.body, sayLike: sayLike, voice: voice, speed: speed)
            var manifest = PreparedAudio.load(snap.id)
            if manifest?.fingerprint != print || manifest?.renderer != renderer {
                PreparedAudio.remove(snap.id)
                let lines = ReadingScript.lines(StoryLayout.blocks(snap.body, title: snap.title), sayLike: sayLike)
                guard !lines.isEmpty else { continue }
                let sections = ReadingScript.sections(lines).map { PreparedAudio.Section(lower: $0.lowerBound, upper: $0.upperBound) }
                let made = PreparedAudio.Manifest(version: PreparedAudio.version, storyID: snap.id, fingerprint: print,
                                                  renderer: renderer, voice: voice, speed: speed, sampleRate: sampleRate,
                                                  lines: lines, sections: sections,
                                                  startLine: ReadingScript.firstLine(lines, atOrAfter: snap.readParagraph) ?? 0,
                                                  createdAt: Date())
                PreparedAudio.save(made)
                manifest = made
            }
            guard let manifest else { continue }
            let size = AudioPrepPlan.estimatedBytes(manifest.lines, speed: speed)
            if size > budget { break }
            budget -= size
            if !manifest.isComplete { out.append(snap.id) }
        }
        return out
    }

    /// Room for about `bytes` more: lets go of prepared audio outside the list to make (books past the
    /// cap or gone), least recently played first. False when there's no room.
    private func makeRoom(for bytes: Int64, keeping current: UUID) -> Bool {
        var total = PreparedAudio.totalBytes()
        guard total + bytes > capBytes else { return true }
        let keep = Set(queue).union([current])
        let candidates = PreparedAudio.allIDs().filter { !keep.contains($0) }.compactMap { id -> (UUID, Date, Int64)? in
            guard let m = PreparedAudio.load(id) else { PreparedAudio.remove(id); return nil }
            return (id, m.lastPlayedAt ?? m.createdAt, m.bytes)
        }.sorted { $0.1 < $1.1 }
        for (id, _, size) in candidates where total + bytes > capBytes {
            PreparedAudio.remove(id)
            total -= size
            EngineLog.add("prepared audio let go to stay under the storage limit")
        }
        return total + bytes <= capBytes
    }

    var queue: [UUID] {
        get { (UserDefaults.standard.stringArray(forKey: Self.queueKey) ?? []).compactMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue.map(\.uuidString), forKey: Self.queueKey) }
    }

    enum State: Equatable {
        case none, queued, making(Int, Int), partly(Int, Int), ready
    }

    func state(_ story: LiteratureStory) -> State {
        _ = revision
        let voice = PreparedAudio.prepVoice
        let speed = VoiceCenter.shared.speed
        let manifest = PreparedAudio.load(story.id)
        let current = manifest.map { $0.fingerprint == PreparedAudio.fingerprint(title: story.title, body: story.body, voice: voice, speed: speed) } ?? false
        if running == story.id, let manifest { return .making(manifest.readySections, manifest.sections.count) }
        if current, let manifest {
            if manifest.isComplete { return .ready }
            if queue.contains(story.id) { return manifest.readySections > 0 ? .making(manifest.readySections, manifest.sections.count) : .queued }
            return .partly(manifest.readySections, manifest.sections.count)
        }
        return queue.contains(story.id) ? .queued : .none
    }

    /// Plans `story` (its lines and parts) and puts it in line to be made on the charger.
    func prepare(_ story: LiteratureStory, now: Bool = false) {
        plan(story)
        var list = queue.filter { $0 != story.id }
        list.insert(story.id, at: 0)
        queue = list
        revision += 1
        if now { runNow() } else { Self.schedule() }
    }

    func remove(_ story: LiteratureStory) {
        if running == story.id { task?.cancel() }
        queue = queue.filter { $0 != story.id }
        PreparedAudio.remove(story.id)
        revision += 1
    }

    func removeAll() {
        task?.cancel()
        queue = []
        PreparedAudio.removeAll()
        revision += 1
    }

    /// Writes the manifest for `story` (keeps parts already made when nothing changed).
    private func plan(_ story: LiteratureStory) {
        let voice = PreparedAudio.prepVoice
        let speed = VoiceCenter.shared.speed
        let print = PreparedAudio.fingerprint(title: story.title, body: story.body, voice: voice, speed: speed)
        if let existing = PreparedAudio.load(story.id), existing.fingerprint == print, existing.renderer == renderer.id { return }
        PreparedAudio.remove(story.id)
        let blocks = StoryLayout.blocks(story.body, title: story.title)
        let lines = ReadingScript.lines(blocks, sayLike: PreparedAudio.sayLike)
        guard !lines.isEmpty else { return }
        let sections = ReadingScript.sections(lines).map { PreparedAudio.Section(lower: $0.lowerBound, upper: $0.upperBound) }
        let start = ReadingScript.firstLine(lines, atOrAfter: story.readParagraph) ?? 0
        PreparedAudio.save(PreparedAudio.Manifest(version: PreparedAudio.version, storyID: story.id, fingerprint: print,
                                                  renderer: renderer.id, voice: voice, speed: speed, sampleRate: renderer.sampleRate,
                                                  lines: lines, sections: sections, startLine: start, createdAt: Date()))
    }

    // MARK: When it runs

    var isRunning: Bool { task != nil }

    /// Prepare now (his tap): runs even with Hope open, still only while the phone is cool.
    func runNow() {
        start(reason: "tapped", keepGoing: true)
    }

    /// Night mode's tick, while it allows work and nothing else runs.
    func nightTick() {
        guard task == nil, !queue.isEmpty, JobCenter.shared.running == nil, !ComicJobs.shared.anyRunning,
              !ReadAloudCenter.shared.isActive else { return }
        start(reason: "Night mode")
    }

    var hasWork: Bool { !queue.isEmpty && PreparedAudio.engineInstalled }

    private func start(reason: String, keepGoing: Bool = false, onEnd: (@MainActor (Bool) -> Void)? = nil) {
        guard task == nil else { return }
        guard PreparedAudio.engineInstalled else { note = "Download her voice first (Settings > Her voice)."; return }
        EngineLog.add("preparing read-aloud audio (\(reason))")
        // Prepare now: keeps going when he switches apps (his request), like a photo does.
        if keepGoing { holdBackgroundTime() }
        task = Task { [weak self] in
            // Overnight (not his tap): her chat model is let go first, so her voice model never sits in
            // memory beside it while he sleeps. The next reply loads it again.
            if !keepGoing { await LLMEngine.shared.unload() }
            let finished = await self?.work() ?? false
            guard let self else { return }
            self.releaseBackgroundTime(success: finished)
            self.task = nil
            self.running = nil
            self.progress = nil
            self.revision += 1
            VoiceCenter.shared.scheduleIdleRelease()
            onEnd?(finished)
        }
    }

    func stop() { task?.cancel() }

    /// True when the queue is empty at the end.
    private func work() async -> Bool {
        var storiesDone = 0
        while !Task.isCancelled, let id = queue.first {
            // Away from Hope and off the charger, Prepare now finishes the book it started, no more.
            if storiesDone > 0, holdsBackgroundTime, UIApplication.shared.applicationState != .active, !Self.charging {
                return false
            }
            storiesDone += 1
            guard var manifest = PreparedAudio.load(id) else { queue = queue.filter { $0 != id }; continue }
            running = id
            revision += 1
            for index in ReadingScript.sectionOrder(manifest.sections.map(\.lines), from: manifest.startLine)
            where !manifest.sections[index].isReady {
                let need = AudioPrepPlan.estimatedBytes(Array(manifest.lines[manifest.sections[index].lines]), speed: manifest.speed)
                guard makeRoom(for: need, keeping: id) else {
                    note = "The storage limit for prepared audio is full."
                    queue = queue.filter { $0 != id }
                    break
                }
                guard await makeSection(&manifest, index) else { return false }
                PreparedAudio.save(manifest)
                revision += 1
                showProgress(Double(manifest.readySections) / Double(max(1, manifest.sections.count)))
            }
            if manifest.isComplete {
                queue = queue.filter { $0 != id }
                EngineLog.add("read-aloud audio ready (\(manifest.sections.count) parts, \(ByteCountFormatter.string(fromByteCount: manifest.bytes, countStyle: .file)))")
            }
        }
        return queue.isEmpty
    }

    /// Makes one part. False when it had to stop (heat, a photo or her chat needing the phone, cancelled).
    private func makeSection(_ manifest: inout PreparedAudio.Manifest, _ index: Int) async -> Bool {
        var samples: [Float] = []
        var frames: [Int] = []
        for line in manifest.sections[index].lines {
            if Task.isCancelled { return false }
            if PreparedAudio.useChatterbox, ReadAloudCenter.shared.isActive {
                // One voice model at a time: Chatterbox waits while she reads live with Kokoro.
                note = "Paused while she reads aloud. It goes on later."
                return false
            }
            // One heavy model at a time overnight: her voice model beside her chat model (a comic being
            // written) was enough memory for iOS to close Hope in the night.
            if ComicJobs.shared.anyRunning {
                note = "Paused while a comic is being made. It goes on later."
                EngineLog.add("read-aloud prep paused: a comic is being made")
                return false
            }
            if ModelStore.currentHeat >= .serious {
                note = "Stopped making audio: the phone got warm. It goes on when it cools."
                EngineLog.add("read-aloud prep paused: phone warm")
                return false
            }
            // Wait for her chat model or a photo; give up after a minute (it tries again later).
            let began = Date()
            while ImageEngine.shared.activity.isBusy || !VoiceGate.shared.tryBeginVoice(stop: { Task { @MainActor in AudioPrep.shared.stop() } }) {
                if Task.isCancelled || Date().timeIntervalSince(began) > 60 { return false }
                try? await Task.sleep(for: .milliseconds(500))
            }
            do {
                let made = try await renderer.render(manifest.lines[line].text, voice: manifest.voice, speed: manifest.speed)
                VoiceGate.shared.endVoice()
                samples.append(contentsOf: made)
                frames.append(made.count)
            } catch {
                VoiceGate.shared.endVoice()
                if !Task.isCancelled {
                    note = "Making audio stopped: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                    EngineLog.add("read-aloud prep failed: \(error)")
                }
                return false
            }
            // A short rest between lines keeps the phone cooler.
            try? await Task.sleep(for: .milliseconds(ModelStore.currentHeat >= .fair ? 400 : 60))
        }
        let name = "part-\(index).m4a"
        let url = PreparedAudio.folder(manifest.storyID).appending(path: name)
        let rate = manifest.sampleRate
        let written = samples
        do {
            let bytes = try await Task.detached(priority: .utility) { try PreparedAudio.write(written, sampleRate: rate, to: url) }.value
            manifest.sections[index].file = name
            manifest.sections[index].frames = frames
            manifest.sections[index].bytes = bytes
            note = nil
            return true
        } catch {
            note = "Saving audio failed: \(error.localizedDescription)"
            EngineLog.add("read-aloud prep save failed: \(error)")
            return false
        }
    }

    // MARK: Keeps going when he leaves Hope (Prepare now)

    @ObservationIgnored private var shortTime: UIBackgroundTaskIdentifier = .invalid
    /// The iOS 26 continued-processing task (generic "Working" banner, never names the work).
    @ObservationIgnored private var continued: AnyObject?
    private var holdsBackgroundTime: Bool { shortTime != .invalid || continued != nil }

    private static var charging: Bool {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        return device.batteryState == .charging || device.batteryState == .full
    }

    /// Asked for while Hope is in front (iOS allows it only then).
    private func holdBackgroundTime() {
        guard UIApplication.shared.applicationState == .active, !holdsBackgroundTime else { return }
        shortTime = UIApplication.shared.beginBackgroundTask(withName: "task") { [weak self] in
            MainActor.assumeIsolated { self?.shortTimeEnded() }
        }
        if #available(iOS 26.0, *) { submitContinued() }
    }

    private func shortTimeEnded() {
        let ending = shortTime
        shortTime = .invalid
        // Without continued processing (or a charger window) the work stops here; finished parts are kept.
        if continued == nil, Self.held == nil { stop() }
        if ending != .invalid { UIApplication.shared.endBackgroundTask(ending) }
    }

    private func releaseBackgroundTime(success: Bool) {
        if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
            if success { task.progress.completedUnitCount = task.progress.totalUnitCount }
            task.setTaskCompleted(success: success)
        }
        continued = nil
        if shortTime != .invalid {
            UIApplication.shared.endBackgroundTask(shortTime)
            shortTime = .invalid
        }
    }

    private func showProgress(_ fraction: Double) {
        if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
            task.progress.totalUnitCount = 1000
            task.progress.completedUnitCount = Int64((min(max(fraction, 0), 1) * 1000).rounded())
            task.updateTitle(BackgroundPolicy.title(.download), subtitle: BackgroundPolicy.subtitle(fraction: fraction))
        }
    }

    @available(iOS 26.0, *)
    private func submitContinued() {
        // A fresh identifier each time: registering one twice ends the app.
        let identifier = BackgroundPolicy.identifier(job: UUID())
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else { return }
                let prep = AudioPrep.shared
                guard prep.task != nil else {
                    task.setTaskCompleted(success: false)
                    return
                }
                task.progress.totalUnitCount = 1000
                task.expirationHandler = {
                    // He stopped it from the system banner, or iOS needed the time back.
                    Task { @MainActor in AudioPrep.shared.stop() }
                }
                prep.continued = task
            }
        }
        guard registered else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: BackgroundPolicy.title(.download),
                                                       subtitle: BackgroundPolicy.subtitle(fraction: 0))
        request.strategy = .fail
        do { try BGTaskScheduler.shared.submit(request) } catch {
            EngineLog.add("read-aloud prep: continued processing refused (\(error.localizedDescription))")
        }
    }

    // MARK: Background window on the charger (screen off)

    private static var held: BGProcessingTask?

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let task = task as? BGProcessingTask else { return }
            Task { @MainActor in AudioPrep.handle(task) }
        }
    }

    /// He left Hope with audio waiting to be made: ask iOS for a window on the charger.
    static func schedule() {
        guard !shared.queue.isEmpty else { return }
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        do { try BGTaskScheduler.shared.submit(request) } catch {
            // Refused (Low Power Mode, Background App Refresh off): Night mode or Prepare now still work.
        }
    }

    private static func handle(_ task: BGProcessingTask) {
        guard held == nil else { task.setTaskCompleted(success: false); return }
        held = task
        // A comic being made overnight has the phone: audio waits for the next window.
        if ComicJobs.shared.anyRunning {
            EngineLog.add("read-aloud prep waits: a comic is being made")
            finish(task, success: false)
            return
        }
        task.expirationHandler = {
            Task { @MainActor in
                AudioPrep.shared.stop()
                AudioPrep.finish(task, success: false)
            }
        }
        shared.start(reason: "charger, screen off") { finished in
            AudioPrep.finish(task, success: finished)
        }
        if shared.task == nil { finish(task, success: false) }
    }

    private static func finish(_ task: BGProcessingTask, success: Bool) {
        guard held === task else { return }
        held = nil
        task.setTaskCompleted(success: success)
        if !success { schedule() }
    }
}

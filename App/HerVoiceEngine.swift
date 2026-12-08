import AVFoundation
import Foundation
import Observation
import UIKit
import HopeCore
import KokoroTTS
import MLX

/// Her voice's word-to-sound step (Misaki, inside KokoroTTS) has a small fallback network for words
/// it doesn't know, and it runs on MLX, whose default device is the GPU. On the GPU it heats the
/// phone, and in the background iOS refuses GPU work and MLX aborts the app (the crash when he left
/// Hope while she was reading). Everything MLX does in Hope runs on the CPU instead.
enum VoiceMLX {
    /// Called before her voice first loads (nothing else in Hope uses MLX), so MLX's default device
    /// starts as the CPU. Not at launch: touching MLX starts its Metal setup, which aborts where there
    /// is no usable GPU (the Simulator in CI) and isn't needed until she speaks.
    private static var pinned = false
    static func useCPUEverywhere() {
        guard !pinned else { return }
        pinned = true
        Device.setDefault(device: .cpu)
    }

    /// Runs a speech call with MLX on the CPU (also covers tasks that started before launch set it).
    static func onCPU<R>(_ body: () async throws -> R) async rethrows -> R {
        useCPUEverywhere()
        return try await Device.withDefaultDevice(.cpu, body)
    }
}

/// Keeps her voice from ever running beside the heavy models (the phone overheats). Speech is made
/// only while neither her chat model is writing nor a photo is drawing, and those wait for speech
/// being made (a second or two for a reply) before they start. Only the making of speech counts:
/// playing finished audio is light and goes on during either.
final class VoiceGate: @unchecked Sendable {
    static let shared = VoiceGate()

    /// The longest her chat model or a photo waits for speech being made before it is stopped.
    static let waitLimit: TimeInterval = 20

    private let lock = NSLock()
    private var heavy = 0
    private var making = false
    private var stopMaking: (@Sendable () -> Void)?

    /// Starts making speech when nothing heavy is running. `stop` is called if heavy work has
    /// waited `waitLimit` for it.
    func tryBeginVoice(stop: @escaping @Sendable () -> Void) -> Bool {
        lock.withLock {
            guard heavy == 0, !making else { return false }
            making = true
            stopMaking = stop
            return true
        }
    }

    func endVoice() {
        lock.withLock {
            making = false
            stopMaking = nil
        }
    }

    var isMaking: Bool { lock.withLock { making } }

    /// Her chat model or the photo model is about to work: wait while speech is being made, then
    /// (for a photo) let the voice model go so the two are never in memory together.
    func beginHeavy(_ what: String, releaseVoiceModel: Bool) async {
        if enterHeavy() { await waitForVoice(what) }
        if releaseVoiceModel { await VoiceCenter.shared.releaseModel(reason: what) }
    }

    /// Counts heavy work in without waiting; true when speech is being made right now (then call
    /// `waitForVoice`). Lets her chat model skip any suspension in the usual case.
    func enterHeavy() -> Bool {
        lock.withLock { () -> Bool in
            heavy += 1
            return making
        }
    }

    func waitForVoice(_ what: String) async {
        EngineLog.add("\(what) waits for her voice to finish speaking")
        let started = Date()
        var stopped = false
        while isMaking {
            let waited = Date().timeIntervalSince(started)
            if !stopped, waited > Self.waitLimit {
                stopped = true
                EngineLog.add("her voice stopped so \(what) can start")
                let stop = lock.withLock { stopMaking }
                stop?()
            }
            if waited > Self.waitLimit + 10 { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func endHeavy() {
        lock.withLock { heavy = max(0, heavy - 1) }
    }
}

/// Her voice's download (about 200 MB, once) from his private `voice-v1` release: the Kokoro
/// runtime bundle file by file, each checked against its SHA-256, the same path as the upscaler
/// and shape packs. The Kokoro SDK compiles its models for this phone on first use.
@MainActor
@Observable
final class VoiceModelStore {
    static let shared = VoiceModelStore()

    enum State: Equatable {
        case missing
        case working(String, Double)
        case checking
        case ready
        case failed(String)
    }

    private(set) var state: State = .missing
    private var task: Task<Void, Never>?

    nonisolated static var folder: URL { Storage.directory.appending(path: "Models/Voice", directoryHint: .isDirectory) }
    /// Where the SDK keeps the models it compiled for this phone (outside the checked folder).
    nonisolated static var compiledFolder: URL { Storage.directory.appending(path: "Models/VoiceCompiled", directoryHint: .isDirectory) }
    nonisolated static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: PrivateModelInstall.readyMarker).path)
    }
    /// The voices the installed release has (its list is kept beside the files).
    nonisolated static var installedVoices: [String] {
        guard let data = try? Data(contentsOf: folder.appending(path: HerVoice.manifestAsset)),
              let manifest = try? JSONDecoder().decode(HerVoice.Manifest.self, from: data) else { return [HerVoice.defaultVoiceID] }
        return manifest.voices
    }
    /// Shown before the download, until the release's own list says otherwise.
    static let approximateSize = "200 MB"

    init() { refresh() }

    func refresh() {
        guard task == nil else { return }
        if case .failed = state, !Self.isInstalled { return }
        state = Self.isInstalled ? .ready : .missing
    }

    var isWorking: Bool { task != nil }

    var statusText: String {
        switch state {
        case .missing: "Not downloaded (about \(Self.approximateSize))."
        case .working(let what, let fraction): "\(what) \(Int(fraction * 100))%"
        case .checking: "Checking the files…"
        case .ready: "Ready."
        case .failed(let reason): "The download didn't finish: \(reason)"
        }
    }

    var guidePhase: ModelGuide.DownloadPhase {
        switch state {
        case .missing: .missing
        case .working(let what, let fraction): fraction >= 1 ? .checking : .downloading(fraction, what)
        case .checking: .checking
        case .ready: .ready
        case .failed(let why): .failed(why)
        }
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
            ModelGuideCenter.shared.milestone(.voice)
        }
    }

    func cancel() {
        task?.cancel()
    }

    /// Removes her voice from the phone (it can be downloaded again).
    func remove() {
        guard task == nil else { return }
        VoiceCenter.shared.stop()
        Task {
            await VoiceCenter.shared.releaseModel(reason: "removing her voice")
            try? FileManager.default.removeItem(at: Self.folder)
            try? FileManager.default.removeItem(at: Self.compiledFolder)
            self.state = .missing
        }
    }

    private func install(token: String) async {
        let installer = PrivateModelInstaller(repo: PrivateReleases.repo, token: token)
        let background = UIApplication.shared.beginBackgroundTask(withName: "her-voice") {}
        defer { UIApplication.shared.endBackgroundTask(background) }
        do {
            let assets = try await installer.assets(tag: HerVoice.tag)
            let manifest = try await installer.json(HerVoice.Manifest.self, asset: HerVoice.manifestAsset, in: assets)
            if let problem = manifest.problems.first { throw VoiceFailure(text: "Her voice's list is wrong (\(problem)).") }
            guard PrivateModelInstaller.freeSpace > manifest.totalBytes * 2 else {
                throw VoiceFailure(text: "Not enough free space (it needs about \(ByteCountFormatter.string(fromByteCount: manifest.totalBytes * 2, countStyle: .file))).")
            }
            let root = Self.folder.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            Storage.protectModel(root)
            // Kept between tries, so files that already passed their check aren't fetched again.
            let building = root.appending(path: "building-voice", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: building, withIntermediateDirectories: true)
            let total = Double(max(1, manifest.totalBytes))
            var done: Int64 = 0
            for file in manifest.files {
                try Task.checkCancellation()
                let base = done
                state = .working("Downloading her voice…", Double(base) / total)
                try await installer.fetch(file, assets: assets, to: building.appending(path: file.path)) { [weak self] written in
                    Task { @MainActor [weak self] in
                        guard let self, case .working = self.state else { return }
                        self.state = .working("Downloading her voice…", min(0.999, Double(base + written) / total))
                    }
                }
                done += file.size
            }
            state = .checking
            for file in manifest.files {
                try Task.checkCancellation()
                guard try PrivateModelInstaller.sha256(of: building.appending(path: file.path)) == file.sha256 else {
                    throw VoiceFailure(text: "\(file.path) didn't match its checksum.")
                }
            }
            try JSONEncoder().encode(manifest).write(to: building.appending(path: HerVoice.manifestAsset))
            try Data().write(to: building.appending(path: PrivateModelInstall.readyMarker))
            try? FileManager.default.removeItem(at: Self.folder)
            try? FileManager.default.removeItem(at: Self.compiledFolder)
            try FileManager.default.moveItem(at: building, to: Self.folder)
            Storage.protectModel(Self.folder)
            Self.readableWhileLocked(Self.folder)
            EngineLog.add("her voice installed (\(manifest.files.count) files, \(manifest.voices.count) voices)")
            state = .ready
        } catch is CancellationError {
            state = .missing
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// Every file in `folder` readable after the first unlock, so reading aloud can reload her voice
    /// with the screen locked (the app's default protection closes files when the phone locks).
    nonisolated static func readableWhileLocked(_ folder: URL) {
        let manager = FileManager.default
        guard let items = manager.enumerator(at: folder, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in items {
            try? manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        }
    }

    struct VoiceFailure: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }
}

/// Speaks her messages with the voice he picked. One thing at a time: a new tap stops what is
/// playing. Speech is made only when nothing heavy runs (`VoiceGate`), the voice model is let go
/// before any photo, after a minute and a half unused, on a memory warning and in the background.
@MainActor
@Observable
final class VoiceCenter {
    static let shared = VoiceCenter()

    enum Phase: Equatable {
        case idle
        /// Waiting for her to finish writing or a photo to finish drawing.
        case waiting(String)
        /// Loading the voice (the first time on this phone, preparing it too) and making the first words.
        case preparing(String)
        case speaking(String)
    }

    private(set) var phase: Phase = .idle
    /// The last thing that stopped speech, for Settings > Her voice.
    private(set) var note: String?

    /// Her one voice, Kokoro's Nicole (Graham, 2026-12-08: "I don't need to ever change it"). Every
    /// speaker, call, reading and prepared audio uses it; there is no voice picker any more.
    nonisolated static let fixedVoiceID = "af_nicole"
    var voiceID: String {
        VoiceModelStore.installedVoices.contains(Self.fixedVoiceID) ? Self.fixedVoiceID : HerVoice.defaultVoiceID
    }
    /// He picked a voice (the guide's Pick step). Always true now that her voice is fixed.
    var voiceChosen: Bool = true {
        didSet {
            UserDefaults.standard.set(voiceChosen, forKey: "herVoiceChosen")
            ModelGuideCenter.shared.proofChanged()
        }
    }
    /// Read each new reply aloud when it finishes. Off by default.
    var readAloud: Bool = UserDefaults.standard.bool(forKey: "readHerRepliesAloud") {
        didSet {
            UserDefaults.standard.set(readAloud, forKey: "readHerRepliesAloud")
            ModelGuideCenter.shared.proofChanged()
        }
    }
    var speed: Float = (UserDefaults.standard.object(forKey: "herVoiceSpeed") as? Float) ?? 1.0 {
        didSet { UserDefaults.standard.set(speed, forKey: "herVoiceSpeed") }
    }

    @ObservationIgnored private var tts: KokoroTTS?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var playback: VoicePlayback?
    @ObservationIgnored private var idleRelease: Task<Void, Never>?
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    static let idleReleaseAfter: Duration = .seconds(90)
    /// How long a tap waits for her to finish writing or a photo to finish before giving up.
    static let waitLimit: TimeInterval = 180

    init() {
        let center = NotificationCenter.default
        for name in [UIApplication.didReceiveMemoryWarningNotification, UIApplication.didEnterBackgroundNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    // Reading aloud and a call keep going with the screen locked (background audio), and
                    // so does a message she's saying when it plays on headphones, Bluetooth or the car (his
                    // rule; on a speaker MediaHold pauses it until he unlocks).
                    let longListen = ReadAloudCenter.shared.isActive || CallCenter.shared.isActive
                        || (VoiceCenter.shared.isSounding && MediaHold.privateRoute) || AudioPrep.shared.isRunning
                    if name == UIApplication.didEnterBackgroundNotification, longListen { return }
                    VoiceCenter.shared.stop()
                    await VoiceCenter.shared.releaseModel(reason: name == UIApplication.didReceiveMemoryWarningNotification ? "a memory warning" : "Hope going to the background")
                }
            })
        }
    }

    var isInstalled: Bool { VoiceModelStore.isInstalled }

    /// What the speaker under one message shows.
    func state(for key: String) -> Phase {
        switch phase {
        case .waiting(let k) where k == key, .preparing(let k) where k == key, .speaking(let k) where k == key: phase
        default: .idle
        }
    }

    static func key(_ message: ChatMessage) -> String { "message-" + message.id.uuidString }
    static func sampleKey(_ voice: String) -> String { "sample-" + voice }

    /// The speaker under one of her messages: speaks it, or stops it if it's the one playing.
    /// `busy` says whether her chat is working (writing or drawing) right now.
    func toggle(_ message: ChatMessage, busy: @escaping @MainActor () -> Bool) {
        let key = Self.key(message)
        if state(for: key) != .idle { stop(); return }
        let words = HerVoice.spokenText(ImagePrompt.extractMarker(message.text).text)
        guard !words.isEmpty else { return }
        guard HerVoice.tapAllowed(heat: ModelStore.currentHeat) else {
            note = "The phone is too hot to make speech right now. Try again once it cools."
            return
        }
        start(key: key, words: words, voice: voiceID, busy: busy)
    }

    /// A sample of one voice on the voice list.
    func playSample(_ voice: String) {
        let key = Self.sampleKey(voice)
        if state(for: key) != .idle { stop(); return }
        guard HerVoice.tapAllowed(heat: ModelStore.currentHeat) else {
            note = "The phone is too hot to make speech right now. Try again once it cools."
            return
        }
        start(key: key, words: HerVoice.sampleLine, voice: voice, busy: nil)
    }

    /// A reply that just finished, when Read her replies aloud is on.
    func replyFinished(_ message: ChatMessage, inBackground: Bool) {
        let text = ImagePrompt.extractMarker(message.text).text
        let away = inBackground || UIApplication.shared.applicationState != .active
        switch HerVoice.autoRead(enabled: readAloud, installed: isInstalled, inBackground: away,
                                 heat: ModelStore.currentHeat, text: text) {
        case .speak:
            start(key: Self.key(message), words: HerVoice.spokenText(text), voice: voiceID, busy: nil)
        case .skip(let why):
            if readAloud, isInstalled { EngineLog.add("her reply wasn't read aloud: \(why)") }
        }
    }

    /// Her voice is coming out of the speaker or headphones right now.
    var isSounding: Bool {
        if case .speaking = phase { return playback != nil }
        return false
    }

    /// Auto-lock on the phone's speaker: pause where she is (making carries on). True when paused.
    func holdForLock() -> Bool {
        guard let playback else { return false }
        playback.hold()
        return true
    }

    /// Unlocked again: carry on from the same spot.
    func releaseHold() {
        playback?.release()
    }

    func stop() {
        run += 1
        task?.cancel()
        task = nil
        playback?.stop()
        playback = nil
        phase = .idle
    }

    /// Lets the voice model go (never while speech is being made; playing finished audio is fine).
    func releaseModel(reason: String, force: Bool = false) async {
        guard !VoiceGate.shared.isMaking else { return }
        // Reading aloud keeps it between paragraphs, except for a photo or a memory warning.
        if !force, ReadAloudCenter.shared.isActive || AudioPrep.shared.isRunning, reason == "unused for a while" { return }
        // The Chatterbox trial goes by the same rules (before every photo, idle, memory warning).
        ChatterboxEngine.shared.release(reason: reason)
        guard tts != nil else { return }
        tts = nil
        idleRelease?.cancel()
        EngineLog.add("her voice let go: \(reason)")
    }

    private func start(key: String, words: String, voice: String, busy: (@MainActor () -> Bool)?) {
        stop()
        ReadAloudCenter.shared.pause()
        guard isInstalled else { return }
        note = nil
        let mine = run
        let speed = speed
        let voice = VoiceModelStore.installedVoices.contains(voice) ? voice : HerVoice.defaultVoiceID
        phase = .waiting(key)
        task = Task { [weak self] in
            await self?.perform(key: key, words: words, voice: voice, speed: speed, busy: busy, mine: mine)
        }
    }

    private func perform(key: String, words: String, voice: String, speed: Float, busy: (@MainActor () -> Bool)?, mine: Int) async {
        // Never beside her chat model or a photo: wait until both are done.
        let started = Date()
        while true {
            if Task.isCancelled || run != mine { return }
            let chatBusy = busy?() ?? false
            if !chatBusy, !ImageEngine.shared.activity.isBusy,
               VoiceGate.shared.tryBeginVoice(stop: { Task { @MainActor in VoiceCenter.shared.stopMaking(mine) } }) {
                break
            }
            if Date().timeIntervalSince(started) > Self.waitLimit {
                note = "She was busy for a long time, so that message wasn't read. Tap the speaker again."
                finish(mine)
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        var making = true
        func doneMaking() {
            if making { VoiceGate.shared.endVoice(); making = false }
        }
        idleRelease?.cancel()
        phase = .preparing(key)
        var player: VoicePlayback?
        do {
            let playback = try VoicePlayback()
            player = playback
            self.playback = playback
            let began = Date()
            // In its own call, so nothing here keeps the voice model once the speech is made.
            try await makeSpeech(words, voice: voice, speed: speed, into: playback, key: key, mine: mine)
            doneMaking()
            EngineLog.add("her voice made \(words.count) characters in \(String(format: "%.1f", Date().timeIntervalSince(began)))s")
            playback.makingFinished()
            let finished = await playback.waitUntilPlayed()
            if finished { ModelProof.mark(.voiceSpoke, "voice") }
        } catch {
            doneMaking()
            if !(error is CancellationError), !Task.isCancelled, run == mine {
                let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                note = "Her voice didn't play: \(why)"
                EngineLog.add("her voice failed: \(why)")
            }
        }
        doneMaking()
        player?.stop()
        finish(mine)
    }

    private func makeSpeech(_ words: String, voice: String, speed: Float, into playback: VoicePlayback, key: String, mine: Int) async throws {
        let tts = try await loadedTTS()
        try Task.checkCancellation()
        try await VoiceMLX.onCPU { try await tts.synthesizeStreaming(words, voice: KokoroVoiceID(voice), options: KokoroSynthesisOptions(speed: speed)) { audio in
            playback.enqueue(audio)
            Task { @MainActor in VoiceCenter.shared.firstAudio(key: key, mine: mine) }
        } }
    }

    /// Makes `words` into an audio file (for a call prepared ahead). Waits for the voice gate like
    /// any speech; nil if heavy work kept it waiting too long or it failed.
    func renderFile(_ words: String, voice: String, to url: URL) async -> Bool {
        let started = Date()
        while true {
            if !ImageEngine.shared.activity.isBusy, VoiceGate.shared.tryBeginVoice(stop: {}) { break }
            if Date().timeIntervalSince(started) > 60 || Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(250))
        }
        defer { VoiceGate.shared.endVoice() }
        do {
            let tts = try await loadedTTS()
            let audio = try await VoiceMLX.onCPU {
                try await tts.synthesize(words, voice: KokoroVoiceID(voice), options: KokoroSynthesisOptions(speed: speed))
            }
            let buffer = try audio.makePCMBuffer()
            try? FileManager.default.removeItem(at: url)
            let file = try AVAudioFile(forWriting: url, settings: buffer.format.settings)
            try file.write(from: buffer)
            scheduleIdleRelease()
            return true
        } catch {
            EngineLog.add("her call message wasn't made into audio: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
            return false
        }
    }

    private func firstAudio(key: String, mine: Int) {
        guard run == mine, case .preparing = phase else { return }
        phase = .speaking(key)
        MediaHold.shared.watchSpeech()
    }

    /// Heavy work waited too long for this speech: stop making it.
    private func stopMaking(_ mine: Int) {
        guard run == mine else { return }
        stop()
    }

    private func finish(_ mine: Int) {
        guard run == mine else { return }
        task = nil
        playback = nil
        phase = .idle
        if !ReadAloudCenter.shared.isActive, !CallCenter.shared.isActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        scheduleIdleRelease()
    }

    func scheduleIdleRelease() {
        idleRelease?.cancel()
        idleRelease = Task { [weak self] in
            try? await Task.sleep(for: Self.idleReleaseAfter)
            guard !Task.isCancelled, let self, self.phase == .idle else { return }
            await self.releaseModel(reason: "unused for a while")
        }
    }

    /// Lets Kokoro go at once so the Chatterbox trial can load (one voice model in memory at a time).
    func dropKokoroForChatterbox() {
        guard tts != nil else { return }
        tts = nil
        EngineLog.add("her voice let go: Chatterbox loading")
    }

    /// Her voice model for reading aloud and calls (loaded on first use, same rules as above).
    func speechModel() async throws -> KokoroTTS {
        try await loadedTTS()
    }

    /// No GPU anywhere: the Neural Engine and CPU only. It runs with the screen locked (iOS gives a
    /// background app no GPU), never competes with her chat model for the GPU, and runs cooler. The
    /// SDK's ANE + GPU generator is switched off for the same reason (its all-Neural-Engine one is
    /// slower but still many times faster than speech).
    static let computePolicy = KokoroComputePolicy(
        duration: .cpuOnly,
        f0ntrain: .cpuAndNeuralEngine,
        decoderPre: .cpuAndNeuralEngine,
        generator: .cpuAndNeuralEngine
    )

    private func loadedTTS() async throws -> KokoroTTS {
        if let tts { return tts }
        let began = Date()
        ChatterboxEngine.shared.release(reason: "Kokoro loading")
        setenv("KOKORO_HYBRID_GENERATOR", "0", 1)
        try FileManager.default.createDirectory(at: VoiceModelStore.compiledFolder, withIntermediateDirectories: true)
        Storage.protectModel(VoiceModelStore.compiledFolder)
        let loaded = try await VoiceMLX.onCPU { try await KokoroTTS.load(
            resources: .directory(VoiceModelStore.folder, compiledModelsDirectory: VoiceModelStore.compiledFolder),
            computePolicy: Self.computePolicy
        ) }
        VoiceModelStore.readableWhileLocked(VoiceModelStore.compiledFolder)
        EngineLog.add("her voice loaded in \(String(format: "%.1f", Date().timeIntervalSince(began)))s")
        tts = loaded
        return loaded
    }
}

/// Plays her speech as it is made, piece by piece, through one audio player.
final class VoicePlayback: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let lock = NSLock()
    private var connected = false
    private var scheduled = 0
    private var played = 0
    private var makingDone = false
    private var stopped = false
    /// Paused for auto-lock; new pieces queue up without starting playback.
    private var held = false
    private var waiter: CheckedContinuation<Bool, Never>?

    init() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try session.setActive(true)
        engine.attach(node)
    }

    func enqueue(_ audio: KokoroAudio) {
        guard let buffer = try? audio.makePCMBuffer() else { return }
        let ready = lock.withLock { () -> Bool in
            guard !stopped else { return false }
            scheduled += 1
            return true
        }
        guard ready else { return }
        if !lock.withLock({ connected }) {
            engine.connect(node, to: engine.mainMixerNode, format: buffer.format)
            do { try engine.start() } catch { stop(); return }
            lock.withLock { connected = true }
        }
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.piecePlayed()
        }
        if !node.isPlaying, !lock.withLock({ held }) { node.play() }
    }

    func hold() {
        lock.withLock { held = true }
        node.pause()
    }

    func release() {
        let wasHeld = lock.withLock { () -> Bool in
            let was = held
            held = false
            return was && !stopped
        }
        guard wasHeld else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if lock.withLock({ connected }), !engine.isRunning { try? engine.start() }
        node.play()
    }

    func makingFinished() {
        lock.withLock { makingDone = true }
        resumeIfDone()
    }

    /// True when everything made was played; false when it was stopped first.
    func waitUntilPlayed() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                lock.withLock { waiter = continuation }
                resumeIfDone()
            }
        } onCancel: {
            self.stop()
        }
    }

    func stop() {
        let continuation = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            stopped = true
            let c = waiter
            waiter = nil
            return c
        }
        node.stop()
        engine.stop()
        continuation?.resume(returning: false)
    }

    private func piecePlayed() {
        lock.withLock { played += 1 }
        resumeIfDone()
    }

    private func resumeIfDone() {
        let continuation = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            guard let waiter else { return nil }
            if stopped {
                self.waiter = nil
                return waiter
            }
            guard makingDone, played >= scheduled else { return nil }
            self.waiter = nil
            return waiter
        }
        guard let continuation else { return }
        let wasStopped = lock.withLock { stopped }
        continuation.resume(returning: !wasStopped)
    }
}

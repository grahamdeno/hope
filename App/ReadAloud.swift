import AVFoundation
import Foundation
import MediaPlayer
import Observation
import SwiftData
import UIKit
import HopeCore
import KokoroTTS

/// "Read it to me": one of her stories or a book from her library, read aloud with her voice from
/// the paragraph he last reached. It keeps going with the screen locked (background audio), with
/// play, pause and 15 s back / 30 s forward on the lock screen. The lock screen shows only "Audio": no title, name or artwork.
///
/// Speech is made a paragraph at a time through `VoiceGate`, so it never runs beside her chat model
/// or a photo. About three minutes are made ahead, so a photo drawing in between doesn't stop the
/// reading. On a seriously hot phone it stops making more until it cools; at critical it stops.
@MainActor
@Observable
final class ReadAloudCenter {
    static let shared = ReadAloudCenter()

    private(set) var title: String?
    private(set) var storyID: UUID?
    private(set) var isPlaying = false
    /// "Getting her voice ready…", "Paused for the heat", or a problem.
    private(set) var status: String?
    /// The reader block being read now (the reader scrolls to it).
    private(set) var currentBlock: Int?
    /// The text being read, laid out as the reader shows it.
    private(set) var blocks: [StoryLayout.Block] = []
    /// The sentence she's reading now, lit on the page. Estimated from how far into the piece
    /// playing she is (each piece's words spread evenly over its audio).
    struct Lit: Equatable { let block: Int; let range: Range<Int> }
    private(set) var lit: Lit?

    var isActive: Bool { storyID != nil }

    /// Live pacing (Slower / Keep going), for this reading and the next part he picks.
    private(set) var pace: ReadingPace = .normal
    /// Hold: pause at the end of the paragraph being read.
    private(set) var holding = false
    /// The story whose reading just ended (a choice point he may tap next, to read on).
    private(set) var finishedStoryID: UUID?

    /// Something to look at while she reads (the player's eye button); the chat opens it and clears this.
    enum Look: String, Identifiable { case found, photos, slideshow; var id: String { rawValue } }
    var lookRequest: Look?

    /// Who reads to him: one of the voices, for reading only (his request). Nil = her own voice from
    /// Settings > Her voice, which this never changes.
    var readerVoiceID: String? = UserDefaults.standard.string(forKey: "readerVoiceID") {
        didSet { UserDefaults.standard.set(readerVoiceID, forKey: "readerVoiceID") }
    }

    /// The voice reading now.
    var readerVoice: String {
        let installed = VoiceModelStore.installedVoices
        if let readerVoiceID, installed.contains(readerVoiceID) { return readerVoiceID }
        return VoiceCenter.shared.voiceID
    }

    /// Switches the reader; a reading in progress goes on from the piece playing now, in the new voice.
    func setReader(_ id: String?) {
        readerVoiceID = id
        guard isActive else { return }
        // Audio made ahead is in one voice: another voice reads live (or its own prepared audio).
        if prepared != nil || usingPrepared, let story {
            let here = currentBlock
            start(story, from: here)
            return
        }
        play(from: playingIndex)
    }

    @ObservationIgnored private var units: [ReadAloudPlan.Unit] = []
    /// Audio made ahead on the charger for this story (`AudioPrep`): its lines are read from the
    /// files with no model; parts not made yet are read live.
    @ObservationIgnored private var prepared: PreparedAudio.Manifest?
    /// This reading plays audio made ahead (shown on the player).
    private(set) var usingPrepared = false
    /// Next piece to make.
    @ObservationIgnored private var nextToMake = 0
    /// Piece playing now.
    @ObservationIgnored private var playingIndex = 0
    @ObservationIgnored private var bufferedSeconds: Double = 0
    @ObservationIgnored private var maker: Task<Void, Never>?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var node: AVAudioPlayerNode?
    /// Slower plays through this at once (rate with the pitch kept), for live and made-ahead audio alike.
    @ObservationIgnored private var timePitch: AVAudioUnitTimePitch?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private weak var story: LiteratureStory?
    @ObservationIgnored private var commandsReady = false
    /// A guided story gets a short quiet after each paragraph.
    @ObservationIgnored private var guided = false
    /// Seconds of speech in each piece made (without the quiet after it).
    @ObservationIgnored private var speechSeconds: [Int: Double] = [:]
    /// The player's sample time when the piece playing now began.
    @ObservationIgnored private var pieceStartSample: AVAudioFramePosition?
    /// Moves the lit sentence along while the app is in front (nothing runs while it's away).
    @ObservationIgnored private var follower: Task<Void, Never>?

    // MARK: Control

    /// Starts reading `story` from the paragraph he last reached (or `from`).
    func start(_ story: LiteratureStory, from block: Int? = nil) {
        stop()
        guard VoiceModelStore.isInstalled else {
            status = "Download her voice first (Settings > Her voice)."
            return
        }
        let blocks = StoryLayout.blocks(story.body, title: story.title)
        let begin = block ?? story.readParagraph
        var manifest = PreparedAudio.usable(storyID: story.id, title: story.title, body: story.body,
                                            voice: PreparedAudio.prepVoice, speed: VoiceCenter.shared.speed)
        var planned: [ReadAloudPlan.Unit]
        var first = 0
        if let made = manifest {
            planned = made.lines.map { ReadAloudPlan.Unit(text: $0.text, block: $0.block, range: $0.range) }
            first = ReadingScript.firstLine(made.lines, atOrAfter: begin) ?? 0
            manifest?.lastPlayedAt = Date()
            if let manifest { PreparedAudio.save(manifest) }
        } else {
            planned = ReadAloudPlan.units(blocks, from: begin)
            if planned.isEmpty, begin > 0 { planned = ReadAloudPlan.units(blocks) }
        }
        guard !planned.isEmpty else {
            status = "There's no text in this to read. A scanned PDF has only pictures of its pages."
            return
        }
        VoiceCenter.shared.stop()
        CallCenter.shared.endIfActive()
        self.story = story
        storyID = story.id
        title = story.title.isEmpty ? "Story" : story.title
        self.blocks = blocks
        appendChoices(&planned)
        units = planned
        prepared = manifest
        usingPrepared = manifest != nil
        finishedStoryID = nil
        holding = false
        guided = EroticLiterature.isGuided(story.request)
        status = manifest == nil ? "Getting her voice ready…" : nil
        if manifest != nil { EngineLog.add("reading from audio made ahead (\(manifest?.readySections ?? 0) of \(manifest?.sections.count ?? 0) parts)") }
        play(from: first)
        // It plays on her call screen, as her (drops into Picture in Picture when he leaves).
        CallCenter.shared.showReading(context: story.modelContext)
    }

    /// At a choice point she reads his options at the end, then waits for his tap.
    private func appendChoices(_ planned: inout [ReadAloudPlan.Unit]) {
        guard let storyID, let run = StoryRunStore.shared.run(for: storyID), run.isWaiting else { return }
        let spoken = HerVoice.spokenText(EroticLiterature.spokenChoices(run.pending))
        if !spoken.isEmpty { planned.append(ReadAloudPlan.Unit(text: spoken, block: max(blocks.count - 1, 0))) }
    }

    /// Clears a leftover note (a problem, or "download her voice first") from the player.
    func clearStatus() { status = nil }

    func togglePause() {
        isPlaying ? pause() : resume()
    }

    func pause() {
        guard isActive, isPlaying else { return }
        node?.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func resume() {
        guard isActive, !isPlaying else { return }
        if node == nil || nextToMake <= playingIndex {
            play(from: playingIndex)
            return
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        if engine?.isRunning == false { try? engine?.start() }
        node?.play()
        isPlaying = true
        updateNowPlaying()
    }

    // MARK: Pace (Slower / Hold / Keep going)

    /// Slower: from the moment he taps, the audio plays at 85% with the pitch kept (made-ahead audio
    /// too, which can't be remade at another speed), and paragraphs scheduled from now get extra quiet.
    /// It also goes to the next part he picks at a choice point.
    func slower() {
        guard isActive else { return }
        pace = .slower
        timePitch?.rate = pace.playbackRate
        paceNote = "Slower"
        if !isPlaying { holding = false; resume() }
    }

    /// Hold: pause at the end of the sentence playing now (paragraphs were too long to feel it).
    /// A second Hold, or Keep going, cancels it; when paused, Hold reads on.
    func hold() {
        guard isActive else { return }
        if !isPlaying { keepGoing(); return }
        holding.toggle()
        paceNote = holding ? "Pausing after this sentence" : "Reading on"
    }

    /// Back to the usual pace at once, and on from a hold or pause.
    func keepGoing() {
        guard isActive else { return }
        let wasHeld = holding || !isPlaying
        holding = false
        let wasSlower = pace != .normal
        pace = .normal
        timePitch?.rate = pace.playbackRate
        paceNote = wasSlower ? "Usual pace" : (wasHeld ? "Reading on" : "Already at your usual pace")
        if !isPlaying { resume() }
    }

    /// A short line under the pace buttons saying what the last tap did. Clears itself.
    var paceNote: String? {
        didSet {
            guard paceNote != nil else { return }
            paceNoteTask?.cancel()
            paceNoteTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.paceNote = nil
            }
        }
    }
    @ObservationIgnored private var paceNoteTask: Task<Void, Never>?

    /// Next paragraph (a double click on headphones).
    func skip(_ step: Int) {
        guard isActive else { return }
        let here = units.indices.contains(playingIndex) ? units[playingIndex].block : 0
        var target = playingIndex
        if step > 0 {
            target = units.firstIndex { $0.block > here } ?? units.count
        } else {
            let previousBlock = units[..<min(playingIndex, units.count)].last { $0.block < here }?.block
            target = previousBlock.flatMap { block in units.firstIndex { $0.block == block } } ?? 0
        }
        guard target < units.count else { finished(); return }
        play(from: target)
    }

    // MARK: Tap a word, 15 s back, 30 s forward

    /// Reads on from `spot` (a word he tapped on the page): the speech made ahead is dropped and
    /// made again from there.
    func move(to spot: ReadAlong.Spot) {
        guard isActive else { return }
        if let prepared {
            // Lines are whole sentences: she reads on from the start of the tapped word's sentence.
            guard let index = ReadingScript.lineIndex(prepared.lines, block: spot.block, offset: spot.offset) else { return }
            holding = false
            finishedStoryID = nil
            if let story, blocks.indices.contains(spot.block) { story.readParagraph = spot.block }
            play(from: index)
            showLit(at: ReadAlong.Spot(block: units[index].block, offset: units[index].range.lowerBound))
            return
        }
        var planned = ReadAloudPlan.units(blocks, from: spot.block, offset: spot.offset)
        guard !planned.isEmpty else { return }
        appendChoices(&planned)
        units = planned
        holding = false
        finishedStoryID = nil
        if let story, blocks.indices.contains(spot.block) { story.readParagraph = spot.block }
        play(from: 0)
        showLit(at: spot)
    }

    /// Back (negative) or forward by about `seconds` of her reading, landing at a sentence start.
    func skip(seconds: Double) {
        guard isActive else { return }
        if let prepared {
            // Real lengths of the lines made ahead (estimates for the rest).
            let speed = VoiceCenter.shared.speed
            let durations = units.indices.map { i -> Double in
                let speech = prepared.seconds(of: i) ?? speechSeconds[i] ?? ReadAloudPlan.estimatedSeconds(units[i].text, speed: speed)
                return speech + (prepared.lines.indices.contains(i) ? prepared.lines[i].pauseAfter : 0)
            }
            let elapsed = min(max(progressInPiece(), 0), 1) * (speechSeconds[playingIndex] ?? 0)
            if let target = ReadingScript.seek(durations: durations, from: playingIndex, elapsed: elapsed, seconds: seconds) {
                holding = false
                finishedStoryID = nil
                play(from: target)
            } else if seconds > 0 {
                finished()
            }
            return
        }
        guard let here = position() else { return }
        let speed = pace.speed(VoiceCenter.shared.speed)
        if let target = ReadAlong.seek(blocks, from: here, seconds: seconds, speed: speed) {
            move(to: target)
        } else if let last = units.last, last.range.isEmpty, playingIndex < units.count - 1 {
            // Past the last page at a choice point: on to her reading his options.
            play(from: units.count - 1)
        } else if seconds > 0 {
            finished()
        }
    }

    /// Where in the text she is now.
    private func position() -> ReadAlong.Spot? {
        guard units.indices.contains(playingIndex) else { return nil }
        let unit = units[playingIndex]
        guard !unit.range.isEmpty else {
            return ReadAlong.Spot(block: unit.block, offset: paragraph(unit.block)?.count ?? 0)
        }
        let done = min(max(progressInPiece(), 0), 0.999)
        return ReadAlong.Spot(block: unit.block, offset: unit.range.lowerBound + Int(Double(unit.range.count) * done))
    }

    /// How far (0 to 1) into the speech of the piece playing now.
    private func progressInPiece() -> Double {
        guard let start = pieceStartSample, let now = playerSample(),
              let seconds = speechSeconds[playingIndex], seconds > 0, now.rate > 0 else { return 0 }
        return Double(now.sample - start) / now.rate / seconds
    }

    private func playerSample() -> (sample: AVAudioFramePosition, rate: Double)? {
        guard let node, let renderTime = node.lastRenderTime, renderTime.isSampleTimeValid,
              let time = node.playerTime(forNodeTime: renderTime) else { return nil }
        return (time.sampleTime, time.sampleRate)
    }

    private func paragraph(_ block: Int) -> [Character]? {
        guard blocks.indices.contains(block), case .paragraph(let text) = blocks[block] else { return nil }
        return Array(text)
    }

    private func showLit(at spot: ReadAlong.Spot?) {
        guard let spot, let chars = paragraph(spot.block), let range = ReadAlong.sentenceRange(chars, at: spot.offset) else {
            if lit != nil { lit = nil }
            return
        }
        let next = Lit(block: spot.block, range: range)
        if next != lit { lit = next }
    }

    /// Four times a second while Hope is in front and she's reading: moves the lit sentence.
    private func follow() {
        follower?.cancel()
        follower = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.isActive else { return }
                guard self.isPlaying, UIApplication.shared.applicationState == .active else { continue }
                if self.pieceStartSample == nil, self.nextToMake > self.playingIndex {
                    self.pieceStartSample = self.playerSample()?.sample
                }
                if self.pieceStartSample != nil { self.showLit(at: self.position()) }
            }
        }
    }

    func stop() {
        follower?.cancel()
        follower = nil
        lit = nil
        blocks = []
        generation += 1
        maker?.cancel()
        maker = nil
        node?.stop()
        engine?.stop()
        node = nil
        timePitch = nil
        engine = nil
        if let story { try? story.modelContext?.save() }
        story = nil
        storyID = nil
        title = nil
        isPlaying = false
        currentBlock = nil
        units = []
        prepared = nil
        usingPrepared = false
        bufferedSeconds = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        CallCenter.shared.readingEnded()
        if !CallCenter.shared.isActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: Making and playing

    private func play(from index: Int) {
        generation += 1
        let mine = generation
        maker?.cancel()
        node?.stop()
        engine?.stop()
        playingIndex = index
        nextToMake = index
        bufferedSeconds = 0
        speechSeconds = [:]
        pieceStartSample = nil
        currentBlock = units.indices.contains(index) ? units[index].block : nil
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
        } catch {
            status = "The audio couldn't start: \(error.localizedDescription)"
            return
        }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.rate = pace.playbackRate
        engine.attach(node)
        engine.attach(timePitch)
        self.engine = engine
        self.node = node
        self.timePitch = timePitch
        isPlaying = true
        MediaHold.shared.watchSpeech()
        setUpRemoteCommands()
        updateNowPlaying()
        maker = Task { [weak self] in await self?.makeAhead(mine) }
        follow()
    }

    private func makeAhead(_ mine: Int) async {
        var connected = false
        while !Task.isCancelled, generation == mine, nextToMake < units.count {
            if !ReadAloudPlan.shouldMakeMore(bufferedSeconds: bufferedSeconds) {
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            // Made ahead on the charger: read from its file, no model, no heat check needed.
            if let prepared, let made = PreparedAudio.buffer(prepared, line: nextToMake) {
                let index = nextToMake
                let speech = Double(made.frameLength) / made.format.sampleRate
                guard schedule(made, speech: speech, index: index, mine: mine, connected: &connected) else { return }
                continue
            }
            switch ReadAloudPlan.heatAction(ModelStore.currentHeat) {
            case .stop:
                status = "Stopped: the phone is too hot. Tap play once it cools."
                pause()
                return
            case .waitForCool:
                status = "Paused making more until the phone cools; what's ready keeps playing."
                try? await Task.sleep(for: .seconds(10))
                continue
            case .go:
                break
            }
            // Never beside her chat model or a photo.
            guard !ImageEngine.shared.activity.isBusy,
                  VoiceGate.shared.tryBeginVoice(stop: { Task { @MainActor in ReadAloudCenter.shared.maker?.cancel() } }) else {
                try? await Task.sleep(for: .milliseconds(500))
                continue
            }
            let unit = units[nextToMake]
            let index = nextToMake
            var audio: KokoroAudio?
            do {
                let tts = try await VoiceCenter.shared.speechModel()
                let voice = KokoroVoiceID(readerVoice)
                // Always made at his usual speed; Slower is the player's rate, so it acts at once.
                let options = KokoroSynthesisOptions(speed: VoiceCenter.shared.speed)
                audio = try await VoiceMLX.onCPU { try await tts.synthesize(unit.text, voice: voice, options: options) }
            } catch {
                VoiceGate.shared.endVoice()
                if Task.isCancelled || generation != mine { return }
                status = "Her voice stopped: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                EngineLog.add("reading aloud stopped: \(error)")
                pause()
                return
            }
            VoiceGate.shared.endVoice()
            guard generation == mine, let audio, let made = try? audio.makePCMBuffer() else { return }
            guard schedule(made, speech: audio.durationSeconds, index: index, mine: mine, connected: &connected) else { return }
        }
    }

    /// Queues one piece's speech and the quiet after it. False when the audio couldn't start.
    private func schedule(_ made: AVAudioPCMBuffer, speech: Double, index: Int, mine: Int, connected: inout Bool) -> Bool {
        guard generation == mine, let engine, let node, units.indices.contains(index) else { return false }
        let unit = units[index]
        let atParagraphEnd = units.indices.contains(index + 1) && units[index + 1].block != unit.block
        var quiet = ReadAloudPlan.pauseAfter(index, in: units, guided: guided)
            + (atParagraphEnd ? pace.paragraphPause : 0)
        // Sentence lines carry their own quiet (sentence, paragraph and scene-break pauses).
        if let prepared, prepared.lines.indices.contains(index) { quiet += prepared.lines[index].pauseAfter }
        let buffer = Self.withSilence(made, seconds: quiet)
        if !connected {
            if let timePitch {
                engine.connect(node, to: timePitch, format: buffer.format)
                engine.connect(timePitch, to: engine.mainMixerNode, format: buffer.format)
            } else {
                engine.connect(node, to: engine.mainMixerNode, format: buffer.format)
            }
            do { try engine.start() } catch {
                status = "The audio couldn't start: \(error.localizedDescription)"
                return false
            }
            connected = true
            if isPlaying { node.play() }
            status = nil
        }
        let seconds = speech + (buffer === made ? 0 : quiet)
        bufferedSeconds += seconds
        speechSeconds[index] = speech
        nextToMake += 1
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
            Task { @MainActor in ReadAloudCenter.shared.piecePlayed(index, seconds: seconds, generation: mine) }
        }
        // Nothing was playing, so this piece starts now.
        if index == playingIndex, pieceStartSample == nil { pieceStartSample = playerSample()?.sample }
        return true
    }

    /// `buffer` followed by `seconds` of silence, or `buffer` itself when there is nothing to add.
    private static func withSilence(_ buffer: AVAudioPCMBuffer, seconds: Double) -> AVAudioPCMBuffer {
        guard seconds > 0 else { return buffer }
        let extra = AVAudioFrameCount(seconds * buffer.format.sampleRate)
        guard let padded = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength + extra) else {
            return buffer
        }
        let frames = Int(buffer.frameLength)
        let total = Int(buffer.frameLength + extra)
        let channels = Int(buffer.format.channelCount)
        if let from = buffer.floatChannelData, let to = padded.floatChannelData {
            for c in 0..<channels {
                to[c].update(from: from[c], count: frames)
                to[c].advanced(by: frames).update(repeating: 0, count: total - frames)
            }
        } else if let from = buffer.int16ChannelData, let to = padded.int16ChannelData {
            for c in 0..<channels {
                to[c].update(from: from[c], count: frames)
                to[c].advanced(by: frames).update(repeating: 0, count: total - frames)
            }
        } else {
            return buffer
        }
        padded.frameLength = AVAudioFrameCount(total)
        return padded
    }

    private func piecePlayed(_ index: Int, seconds: Double, generation mine: Int) {
        guard generation == mine else { return }
        bufferedSeconds = max(0, bufferedSeconds - seconds)
        // Listening counts toward the shelf's nightly minutes.
        ShelfStore.shared.addReading(seconds)
        playingIndex = index + 1
        speechSeconds[index] = nil
        // The next piece starts now if it's already made; otherwise when it's scheduled.
        pieceStartSample = nextToMake > playingIndex ? playerSample()?.sample : nil
        // Hold pauses at the end of the piece that just played (a sentence, or a short run of them).
        if playingIndex < units.count {
            if holding {
                holding = false
                paceNote = "Paused. Keep going reads on."
                pause()
                return
            }
        }
        // A photo he asked for stopped the making (photos never wait on reading): it picks up again
        // from where it got to, while what's already made keeps playing.
        if maker?.isCancelled ?? true, nextToMake < units.count {
            maker = Task { [weak self] in await self?.makeAhead(mine) }
        }
        if units.indices.contains(playingIndex) {
            let block = units[playingIndex].block
            currentBlock = block
            // Where he is, so the reader (and the next Read it to me) opens there.
            if let story, block > story.readParagraph || block < story.readParagraph - 40 {
                story.readParagraph = block
                if playingIndex % 10 == 0 { try? story.modelContext?.save() }
            }
            updateNowPlaying()
        } else if playingIndex >= units.count {
            finished()
        }
    }

    private func finished() {
        let id = storyID
        if let story { story.readParagraph = 0 }
        status = nil
        stop()
        finishedStoryID = id
    }

    // MARK: Lock screen

    private func updateNowPlaying() {
        guard isActive else { return }
        let done = units.isEmpty ? 0 : Double(playingIndex) / Double(units.count)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Audio",
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyPlaybackProgress: done,
        ]
    }

    private func setUpRemoteCommands() {
        guard !commandsReady else { return }
        commandsReady = true
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { _ in
            Task { @MainActor in ReadAloudCenter.shared.resume() }
            return .success
        }
        commands.pauseCommand.addTarget { _ in
            Task { @MainActor in ReadAloudCenter.shared.pause() }
            return .success
        }
        // Headphone clicks: one = Hold at the end of the sentence playing (or keep going when held),
        // two = Keep going (back to the usual pace; skips ahead when already there), three = Slower.
        commands.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in ReadAloudCenter.shared.hold() }
            return .success
        }
        commands.nextTrackCommand.addTarget { _ in
            Task { @MainActor in
                let reading = ReadAloudCenter.shared
                if reading.pace == .normal, reading.isPlaying, !reading.holding { reading.skip(1) } else { reading.keepGoing() }
            }
            return .success
        }
        commands.previousTrackCommand.addTarget { _ in
            Task { @MainActor in ReadAloudCenter.shared.slower() }
            return .success
        }
        // The lock screen's skip buttons: 15 s back, 30 s forward (same as the call screen).
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: ReadAlong.backSeconds)]
        commands.skipBackwardCommand.isEnabled = true
        commands.skipBackwardCommand.addTarget { _ in
            Task { @MainActor in ReadAloudCenter.shared.skip(seconds: -ReadAlong.backSeconds) }
            return .success
        }
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: ReadAlong.forwardSeconds)]
        commands.skipForwardCommand.isEnabled = true
        commands.skipForwardCommand.addTarget { _ in
            Task { @MainActor in ReadAloudCenter.shared.skip(seconds: ReadAlong.forwardSeconds) }
            return .success
        }
    }
}

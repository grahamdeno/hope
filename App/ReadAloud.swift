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
/// play, pause and skip on the lock screen. The lock screen shows only "Audio": no title, name or artwork.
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
        play(from: playingIndex)
    }

    @ObservationIgnored private var units: [ReadAloudPlan.Unit] = []
    /// Next piece to make.
    @ObservationIgnored private var nextToMake = 0
    /// Piece playing now.
    @ObservationIgnored private var playingIndex = 0
    @ObservationIgnored private var bufferedSeconds: Double = 0
    @ObservationIgnored private var maker: Task<Void, Never>?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var node: AVAudioPlayerNode?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private weak var story: LiteratureStory?
    @ObservationIgnored private var commandsReady = false
    /// A guided story gets a short quiet after each paragraph.
    @ObservationIgnored private var guided = false
    /// Remake what's buffered once the piece playing now ends (the pace changed).
    @ObservationIgnored private var remakeAfterCurrent = false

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
        var planned = ReadAloudPlan.units(blocks, from: begin)
        if planned.isEmpty, begin > 0 { planned = ReadAloudPlan.units(blocks) }
        guard !planned.isEmpty else {
            status = "There's no text in this to read. A scanned PDF has only pictures of its pages."
            return
        }
        VoiceCenter.shared.stop()
        CallCenter.shared.endIfActive()
        self.story = story
        storyID = story.id
        title = story.title.isEmpty ? "Story" : story.title
        // At a choice point she reads his options at the end, then waits for his tap.
        if let run = StoryRunStore.shared.run(for: story.id), run.isWaiting {
            let spoken = HerVoice.spokenText(EroticLiterature.spokenChoices(run.pending))
            if !spoken.isEmpty { planned.append(ReadAloudPlan.Unit(text: spoken, block: max(blocks.count - 1, 0))) }
        }
        units = planned
        finishedStoryID = nil
        holding = false
        guided = EroticLiterature.isGuided(story.request)
        status = "Getting her voice ready…"
        play(from: 0)
        // It plays on her call screen, as her (drops into Picture in Picture when he leaves).
        CallCenter.shared.showReading(context: story.modelContext)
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

    /// Slower voice and longer quiet between paragraphs, from the end of the piece playing now.
    /// It also goes to the next part he picks at a choice point.
    func slower() {
        guard isActive else { return }
        if pace != .slower {
            pace = .slower
            remakeAfterCurrent = true
        }
        if !isPlaying { holding = false; resume() }
    }

    /// Pause at the end of this paragraph. A second Hold, or Keep going, goes on.
    func hold() {
        guard isActive else { return }
        if !isPlaying { keepGoing(); return }
        holding.toggle()
    }

    /// Back to the usual pace, and on from a hold or pause.
    func keepGoing() {
        guard isActive else { return }
        holding = false
        if pace != .normal {
            pace = .normal
            remakeAfterCurrent = true
        }
        if !isPlaying { resume() }
    }

    /// Next or previous paragraph (lock screen skip, or the reader's buttons).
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

    func stop() {
        generation += 1
        maker?.cancel()
        maker = nil
        node?.stop()
        engine?.stop()
        node = nil
        engine = nil
        if let story { try? story.modelContext?.save() }
        story = nil
        storyID = nil
        title = nil
        isPlaying = false
        currentBlock = nil
        units = []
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
        engine.attach(node)
        self.engine = engine
        self.node = node
        isPlaying = true
        MediaHold.shared.watchSpeech()
        setUpRemoteCommands()
        updateNowPlaying()
        maker = Task { [weak self] in await self?.makeAhead(mine) }
    }

    private func makeAhead(_ mine: Int) async {
        var connected = false
        while !Task.isCancelled, generation == mine, nextToMake < units.count {
            if !ReadAloudPlan.shouldMakeMore(bufferedSeconds: bufferedSeconds) {
                try? await Task.sleep(for: .seconds(1))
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
                let options = KokoroSynthesisOptions(speed: pace.speed(VoiceCenter.shared.speed))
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
            guard generation == mine, let audio, let made = try? audio.makePCMBuffer(), let engine, let node else { return }
            let atParagraphEnd = units.indices.contains(index + 1) && units[index + 1].block != unit.block
            let quiet = ReadAloudPlan.pauseAfter(index, in: units, guided: guided)
                + (atParagraphEnd ? pace.paragraphPause : 0)
            let buffer = Self.withSilence(made, seconds: quiet)
            if !connected {
                engine.connect(node, to: engine.mainMixerNode, format: buffer.format)
                do { try engine.start() } catch {
                    status = "The audio couldn't start: \(error.localizedDescription)"
                    return
                }
                connected = true
                if isPlaying { node.play() }
                status = nil
            }
            let seconds = audio.durationSeconds + (buffer === made ? 0 : quiet)
            bufferedSeconds += seconds
            nextToMake += 1
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                Task { @MainActor in ReadAloudCenter.shared.piecePlayed(index, seconds: seconds, generation: mine) }
            }
        }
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
        playingIndex = index + 1
        let paragraphEnded = !units.indices.contains(playingIndex) || !units.indices.contains(index)
            || units[playingIndex].block != units[index].block
        if paragraphEnded, playingIndex < units.count {
            if holding {
                holding = false
                if remakeAfterCurrent {
                    remakeAfterCurrent = false
                    play(from: playingIndex)
                }
                pause()
                return
            }
        }
        // The pace changed: what's buffered was made at the old pace, so make it again from here.
        if remakeAfterCurrent, playingIndex < units.count {
            remakeAfterCurrent = false
            play(from: playingIndex)
            return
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
        // Headphone clicks: one = Hold at the end of the paragraph (or keep going when held),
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
    }
}

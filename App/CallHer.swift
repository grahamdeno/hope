import AVFoundation
import AVKit
import CoreMedia
import Foundation
import Observation
import SwiftData
import SwiftUI
import UIKit
import HopeCore

/// "Call her" (Graham, 2026-12-06): a FaceTime-style screen with her photo slowly drifting while she
/// speaks a short voice message written for the moment. One message is kept ready, written in an
/// idle minute on the charger while her chat model is already loaded (`ChatController.callPrepTick`) and made into
/// audio then, so the call starts at once; otherwise it rings while she writes one. Swiping home
/// turns it into Picture in Picture and her voice keeps playing. After the call her words are in the chat.
@MainActor
@Observable
final class CallCenter {
    static let shared = CallCenter()

    enum Phase: Equatable {
        case idle
        case calling(String)
        case talking(Date)
        case ended(String?)
    }

    /// Voice call: her photo drifting. Video call: the slideshow (`CallSlideshow`).
    /// Reading: Read to me plays on this same screen, as her (Graham, 2026-12-06), and drops into
    /// Picture in Picture when he leaves for the chat, Settings or another app.
    enum Mode: String { case voice, video, reading }

    private(set) var phase: Phase = .idle
    private(set) var mode: Mode = .voice
    var presented = false
    private(set) var photo: UIImage?

    var isActive: Bool {
        switch phase {
        case .calling, .talking: true
        default: false
        }
    }

    @ObservationIgnored let pip = CallPictureInPicture()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var player: AVAudioPlayer?
    /// Paused for auto-lock on the speaker; the call waits instead of ending.
    @ObservationIgnored private var held = false

    /// Her voice is playing on the call right now.
    var isSounding: Bool {
        guard case .talking = phase else { return false }
        return player?.isPlaying == true
    }

    /// Auto-lock on the phone's speaker: pause her message where it is. True when paused.
    func holdForLock() -> Bool {
        guard isSounding, let player else { return false }
        player.pause()
        held = true
        return true
    }

    /// Unlocked again: her message carries on from the same spot.
    func releaseHold() {
        guard held else { return }
        held = false
        try? AVAudioSession.sharedInstance().setActive(true)
        player?.play()
    }

    // MARK: The message kept ready

    private static let readyKey = "callReady"
    nonisolated static var folder: URL { Storage.directory.appending(path: "Voice", directoryHint: .isDirectory) }

    var ready: CallScript.Ready? {
        get {
            UserDefaults.standard.data(forKey: Self.readyKey).flatMap { try? JSONDecoder().decode(CallScript.Ready.self, from: $0) }
        }
        set {
            UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.readyKey)
        }
    }

    func hasFresh(chatCount: Int) -> Bool {
        CallScript.isFresh(ready, now: Date(), chatCount: chatCount, voiceID: VoiceCenter.shared.voiceID)
    }

    /// Keeps `text` as the next call's message and makes its audio now.
    func store(text: String, chatCount: Int) async {
        let voice = VoiceCenter.shared.voiceID
        var next = CallScript.Ready(text: text, createdAt: Date(), chatCount: chatCount, voiceID: voice)
        if let file = await makeAudio(text, voice: voice) { next.audioFile = file }
        ready = next
        EngineLog.add("a call message is ready (\(text.count) characters)")
    }

    private func makeAudio(_ text: String, voice: String) async -> String? {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        Storage.protectModel(Self.folder)
        let name = "call-\(UUID().uuidString.prefix(8)).caf"
        let url = Self.folder.appending(path: name)
        // Older call audio is never needed again.
        for old in (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("call-") {
            try? FileManager.default.removeItem(at: old)
        }
        return await VoiceCenter.shared.renderFile(text, voice: voice, to: url) ? name : nil
    }

    // MARK: The call

    func start(_ mode: Mode = .voice, chat: ChatController, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard !isActive else { presented = true; return }
        self.mode = mode
        photo = Self.herPhoto(context: context)
        presented = true
        guard VoiceModelStore.isInstalled else {
            phase = .ended("Download her voice first: Settings > Her voice.")
            return
        }
        ReadAloudCenter.shared.stop()
        VoiceCenter.shared.stop()
        phase = .calling("Calling…")
        if let photo { pip.begin(photo) }
        task = Task { [weak self] in
            await self?.run(chat: chat, context: context, modelStore: modelStore, settings: settings)
        }
    }

    private func run(chat: ChatController, context: ModelContext, modelStore: ModelStore, settings: AppSettings) async {
        let began = Date()
        let count = ChatController.chatMessages(in: context).count
        var text: String
        var file: String?
        if hasFresh(chatCount: count), let kept = ready {
            text = kept.text
            file = kept.audioFile
        } else {
            // Nothing ready: it rings while she writes one (never beside a reply or a photo).
            let waitStart = Date()
            while chat.isBusy {
                phase = .calling("She'll pick up in a moment…")
                if Date().timeIntervalSince(waitStart) > 120 || Task.isCancelled { return endCall("She couldn't pick up right now. Try again in a minute.") }
                try? await Task.sleep(for: .milliseconds(500))
            }
            phase = .calling("Ringing…")
            guard let written = await chat.writeCallScript(context: context, modelStore: modelStore, settings: settings, onlyIfWarm: false),
                  !Task.isCancelled else {
                return endCall(Task.isCancelled ? nil : "She couldn't pick up right now. Try again in a minute.")
            }
            text = written
        }
        ready = nil
        if file == nil || !FileManager.default.fileExists(atPath: Self.folder.appending(path: file ?? "").path) {
            file = await makeAudio(text, voice: VoiceCenter.shared.voiceID)
        }
        guard !Task.isCancelled else { return }
        guard let file else { return endCall("Her voice didn't play. Try again in a minute.") }
        // A short ring, so picking up feels like a call even when the message was ready.
        let rang = Date().timeIntervalSince(began)
        if rang < 2.5 { try? await Task.sleep(for: .seconds(2.5 - rang)) }
        guard !Task.isCancelled else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            let player = try AVAudioPlayer(contentsOf: Self.folder.appending(path: file))
            self.player = player
            player.play()
        } catch {
            return endCall("Her voice didn't play: \(error.localizedDescription)")
        }
        phase = .talking(Date())
        MediaHold.shared.watchSpeech()
        while let player, player.isPlaying || held, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard !Task.isCancelled else { return }
        try? await Task.sleep(for: .milliseconds(600))
        // Her words stay in the chat, so the call is part of what she remembers.
        let message = ChatMessage(role: .assistant, text: text)
        context.insert(message)
        try? context.save()
        ModelProof.mark(.voiceSpoke, "voice")
        endCall(nil)
    }

    /// The red button, or the call finished.
    func hangUp() {
        task?.cancel()
        endCall(nil)
    }

    /// Another kind of listening started (reading aloud): the call stops quietly.
    func endIfActive() {
        guard isActive else { return }
        hangUp()
        presented = false
    }

    private func endCall(_ problem: String?) {
        task = nil
        held = false
        player?.stop()
        player = nil
        pip.end()
        phase = .ended(problem)
        if !ReadAloudCenter.shared.isActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        guard problem == nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard let self, case .ended(nil) = self.phase else { return }
            self.presented = false
            self.phase = .idle
        }
    }

    func closed() {
        if isActive { hangUp() }
        if mode == .reading {
            // The red button while reading: the reading stops (and with it this screen).
            ReadAloudCenter.shared.stop()
            pip.end()
            mode = .voice
        }
        presented = false
        phase = .idle
    }

    // MARK: Reading on the call screen

    /// Read to me started: show it on the call screen with her photo, ready for Picture in Picture.
    func showReading(context: ModelContext?) {
        guard !isActive else { return }
        mode = .reading
        if let context { photo = Self.herPhoto(context: context) }
        pip.stopIfActive()
        if let photo {
            if !pip.isRunning { pip.begin(photo) }
            pip.onSetPlaying = { playing in
                Task { @MainActor in playing ? ReadAloudCenter.shared.resume() : ReadAloudCenter.shared.pause() }
            }
            pip.isPausedNow = { MainActor.assumeIsolated { !ReadAloudCenter.shared.isPlaying } }
        }
        presented = true
    }

    /// Back to the chat or elsewhere in Hope while she keeps reading: the screen shrinks to Picture in
    /// Picture (when the phone allows it; otherwise the small player in the chat brings it back).
    func minimizeReading() {
        guard mode == .reading else { presented = false; return }
        if pip.isAvailable {
            pip.startNow()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                self.presented = false
            }
        } else {
            presented = false
        }
    }

    /// The reading ended (finished or stopped): the screen and Picture in Picture go too.
    func readingEnded() {
        guard mode == .reading else { return }
        pip.end()
        pip.onSetPlaying = nil
        pip.isPausedNow = nil
        mode = .voice
        presented = false
    }

    var isReadingScreen: Bool { mode == .reading }

    /// Her latest photo in the chat, else her first reference photo.
    static func herPhoto(context: ModelContext) -> UIImage? {
        var descriptor = FetchDescriptor<ChatMessage>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        descriptor.fetchLimit = 60
        let recent = (try? context.fetch(descriptor)) ?? []
        let name = recent.first { $0.role == .assistant && $0.imageFileName != nil && !$0.imageIsAnimated }?.imageFileName
            ?? Relationship.current(in: context).lookRefs.first?.fileName
        guard let name else { return nil }
        return UIImage(contentsOfFile: Storage.imagesDirectory.appending(path: name).path)?
            .preparingThumbnail(of: CGSize(width: 900, height: 1200))
    }
}

/// The view whose layer shows her drifting photo, on the call screen and in Picture in Picture.
final class SampleBufferView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

/// Her photo, slowly zooming and panning (`CallScript.drift`), drawn at 10 frames a second into a
/// sample-buffer layer, which is what Picture in Picture can show. Small frames, CPU only.
final class CallPictureInPicture: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    let view = SampleBufferView()
    private var controller: AVPictureInPictureController?
    private var timer: Timer?
    private var image: CGImage?
    private var started = Date()
    private var pool: CVPixelBufferPool?
    private var format: CMVideoFormatDescription?
    static let size = CGSize(width: 540, height: 720)

    override init() {
        super.init()
        view.displayLayer.videoGravity = .resizeAspectFill
        view.backgroundColor = .black
    }

    func begin(_ photo: UIImage) {
        image = photo.cgImage
        started = Date()
        if controller == nil, AVPictureInPictureController.isPictureInPictureSupported() {
            let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: view.displayLayer, playbackDelegate: self)
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            controller.canStartPictureInPictureAutomaticallyFromInline = true
            controller.requiresLinearPlayback = true
            self.controller = controller
        }
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.drawFrame() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        drawFrame()
    }

    /// The video call's slideshow moved on: Picture in Picture shows that picture from now on.
    func show(_ photo: UIImage) {
        guard timer != nil else { return }
        image = photo.cgImage
    }

    func end() {
        timer?.invalidate()
        timer = nil
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        view.displayLayer.flushAndRemoveImage()
        image = nil
    }

    var isRunning: Bool { timer != nil }

    func stopIfActive() {
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
    }

    /// The call screen's Picture in Picture button.
    func startNow() {
        controller?.startPictureInPicture()
    }

    var isAvailable: Bool { controller?.isPictureInPicturePossible == true }

    /// The reading screen went dark (two minutes untouched): no frames drawn unless Picture in Picture shows them.
    var dimmed = false

    private func drawFrame() {
        guard let image else { return }
        if dimmed, controller?.isPictureInPictureActive != true { return }
        if pool == nil {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(Self.size.width),
                kCVPixelBufferHeightKey as String: Int(Self.size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ]
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        }
        guard let pool else { return }
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
        guard let pixelBuffer else { return }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let width = CVPixelBufferGetWidth(pixelBuffer), height = CVPixelBufferGetHeight(pixelBuffer)
        if let context = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer), width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer), space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            context.interpolationQuality = .medium
            let drift = CallScript.drift(at: Date().timeIntervalSince(started))
            let frame = CGSize(width: width, height: height)
            // Fill the frame (aspect fill), then zoom and pan a little.
            let fill = max(frame.width / CGFloat(image.width), frame.height / CGFloat(image.height)) * CGFloat(drift.scale)
            let drawn = CGSize(width: CGFloat(image.width) * fill, height: CGFloat(image.height) * fill)
            let origin = CGPoint(x: (frame.width - drawn.width) / 2 + CGFloat(drift.dx) * frame.width,
                                 y: (frame.height - drawn.height) / 2 + CGFloat(drift.dy) * frame.height)
            context.draw(image, in: CGRect(origin: origin, size: drawn))
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        if format == nil {
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        }
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 10),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if view.displayLayer.status == .failed { view.displayLayer.flush() }
        view.displayLayer.enqueue(sample)
    }

    // MARK: Picture in Picture playback (a live picture: no seeking, never paused)

    /// While reading: Picture in Picture's play/pause works the reading.
    var onSetPlaying: ((Bool) -> Void)?
    var isPausedNow: (() -> Bool)?

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        onSetPlaying?(playing)
        controller?.invalidatePlaybackState()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        isPausedNow?() ?? false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in CallCenter.shared.presented = true }
        completionHandler(true)
    }
}

/// Shows `CallPictureInPicture.view` inside SwiftUI.
private struct DriftingPhoto: UIViewRepresentable {
    let view: SampleBufferView
    func makeUIView(context: Context) -> SampleBufferView { view }
    func updateUIView(_ uiView: SampleBufferView, context: Context) {}
}

/// The call screen: her photo filling it, her name, the call state and the red button.
struct CallView: View {
    @Query private var relationships: [Relationship]
    /// While she reads, the screen goes dark after `ReadingScreen.darkAfter` without a touch (his
    /// read-along glances last under two minutes; a lit screen on the charger heats the phone).
    @State private var lastTouch = Date()
    @State private var dark = false

    var body: some View {
        let call = CallCenter.shared
        ZStack {
            Color.black.ignoresSafeArea()
            if call.photo != nil {
                // Always in the view tree: it is what Picture in Picture shows.
                DriftingPhoto(view: call.pip.view)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            } else if call.mode != .video {
                HerAvatar(size: 180)
            }
            if call.mode == .video {
                CallSlideshow { call.pip.show($0) }
            }
            LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            if call.mode == .reading {
                ReadingCallControls(name: HerName.of(relationships))
            } else {
            VStack(spacing: 6) {
                Text(HerName.of(relationships))
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(statusText(call.phase))
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                Spacer()
                HStack(spacing: 56) {
                    if call.isActive, call.pip.isAvailable {
                        roundButton("pip.enter", color: .white.opacity(0.25), label: "Picture in Picture") { call.pip.startNow() }
                    }
                    roundButton("phone.down.fill", color: .red, label: call.isActive ? "End call" : "Close") { call.closed() }
                }
                .padding(.bottom, 40)
            }
            .padding(.top, 60)
            }
        }
        .statusBarHidden()
        .simultaneousGesture(TapGesture().onEnded { wake() })
        .overlay {
            if dark, call.mode == .reading {
                Color.black
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { wake() }
                    .accessibilityLabel("Screen dark to keep the phone cool. Tap to show.")
                    .transition(.opacity)
            }
        }
        .task(id: lastTouch) {
            guard call.mode == .reading else { return }
            try? await Task.sleep(for: ReadingScreen.darkAfter)
            guard !Task.isCancelled, call.mode == .reading else { return }
            withAnimation(.easeInOut(duration: 0.6)) { dark = true }
            call.pip.dimmed = true
        }
        .onDisappear { call.pip.dimmed = false }
    }

    private func wake() {
        if dark { withAnimation(.easeInOut(duration: 0.25)) { dark = false } }
        CallCenter.shared.pip.dimmed = false
        lastTouch = Date()
    }

    private func statusText(_ phase: CallCenter.Phase) -> String {
        switch phase {
        case .idle: ""
        case .calling(let what): what
        case .talking(let since): CallScript.clock(Date().timeIntervalSince(since))
        case .ended(let problem): problem ?? "Call ended"
        }
    }

    private func roundButton(_ symbol: String, color: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .background(color, in: Circle())
        }
        .accessibilityLabel(label)
    }
}

enum ReadingScreen {
    /// How long the reading screen stays lit without a touch.
    static let darkAfter: Duration = .seconds(120)
}

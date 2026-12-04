import SwiftUI
import UIKit
import AVFoundation
import HopeCore

/// Full-screen video with press-and-hold seek on the sides (right to go forward, left to go back),
/// a short tap to show or hide the controls, and swipe down to close. Pinch zooms from 1x to 4x
/// under the fingers, a one-finger drag pans while zoomed, and a double-tap toggles 1x and 2x at
/// the tapped point. At 1x a drag or hold seeks as before. The 10-second jump stays on the
/// accessibility actions. Playback that reaches the end on its own starts again at the beginning
/// until he pauses or leaves. Delete is the viewer's top-right button: it asks first, then this
/// player lets go of the file. No share, save, AirPlay or sound effects. Used by every full-screen
/// video viewer; inline looping videos in the chat are a different view and stay unchanged.
struct SeekableVideoPlayer: View {
    let player: AVPlayer
    var onClose: () -> Void
    /// How far the video is pulled down for swipe-to-close (0 at rest), so the presenter can fade
    /// its own chrome, like a close button, along with it.
    var onDismissDrag: (CGFloat) -> Void
    /// True while pinched in, so a gallery pager stops turning pages.
    var onZoomed: (Bool) -> Void
    /// The viewer's Delete button calls this. The player on screen registers pause, resume and release.
    var deleteTrigger: VideoDeleteTrigger?
    @StateObject private var controller: VideoSeekController

    init(player: AVPlayer, onClose: @escaping () -> Void, onDismissDrag: @escaping (CGFloat) -> Void = { _ in },
         onZoomed: @escaping (Bool) -> Void = { _ in }, deleteTrigger: VideoDeleteTrigger? = nil) {
        self.player = player
        self.onClose = onClose
        self.onDismissDrag = onDismissDrag
        self.onZoomed = onZoomed
        self.deleteTrigger = deleteTrigger
        _controller = StateObject(wrappedValue: VideoSeekController(player: player))
    }

    var body: some View {
        SeekableVideoPlayerBody(controller: controller, onClose: onClose, onZoomed: onZoomed, deleteTrigger: deleteTrigger)
            .onChange(of: controller.dismissDrag) { _, drag in onDismissDrag(drag) }
    }
}

/// Lets the Delete button in the viewer's top bar drive the video that is actually playing.
/// A later page replacing an earlier one does not get cleared by the page that left.
@MainActor
final class VideoDeleteTrigger {
    private var generation = 0
    private var pauseHook: () -> Void = {}
    private var resumeHook: () -> Void = {}
    private var releaseHook: () -> Void = {}

    func claim(pause: @escaping () -> Void, resume: @escaping () -> Void, release: @escaping () -> Void) -> Int {
        generation += 1
        pauseHook = pause
        resumeHook = resume
        releaseHook = release
        return generation
    }

    func resign(_ token: Int) {
        guard token == generation else { return }
        generation += 1
        pauseHook = {}
        resumeHook = {}
        releaseHook = {}
    }

    func pause() { pauseHook() }
    func resume() { resumeHook() }
    func release() { releaseHook() }
}

@MainActor
private final class VideoSeekController: ObservableObject {
    nonisolated(unsafe) let player: AVPlayer
    @Published var time: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var isPlaying = false
    @Published var hold: VideoSeek.Direction?
    @Published var indicator: String?
    @Published var dismissDrag: CGFloat = 0
    @Published var showControls = true

    private var wasPlaying = false
    /// He tapped pause, or a hold stopped on the end. Reaching the end while this is set does not loop.
    private var pausedByUser = false
    /// A hold reached the end and was released there. The playhead stays; playback does not loop.
    private var heldToEnd = false
    /// A restart-from-the-start seek is in flight, so a zero rate during it is not a pause.
    private var looping = false
    /// The delete confirmation is up. Remembers whether playback should continue if he cancels.
    private var promptActive = false
    private var promptWasPaused = false
    nonisolated(unsafe) private var observer: Any?
    nonisolated(unsafe) private var endToken: NSObjectProtocol?
    nonisolated(unsafe) private var holdTask: Task<Void, Never>?
    nonisolated(unsafe) private var hideTask: Task<Void, Never>?
    private var seekInFlight = false
    private var pendingSeek: TimeInterval?
    nonisolated(unsafe) private var stopped = false

    init(player: AVPlayer) {
        self.player = player
        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        observer = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] t in
            let seconds = t.isNumeric ? t.seconds : 0
            let itemDuration = player.currentItem?.duration
            let dur = itemDuration?.isNumeric == true ? itemDuration!.seconds : 0
            let playing = player.rate != 0
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.time = seconds
                if dur > 0 { self.duration = dur }
                if self.hold == nil, !self.looping, !self.promptActive { self.isPlaying = playing }
            }
        }
        if let item = player.currentItem {
            endToken = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.playbackReachedEnd()
                }
            }
        }
        scheduleHideControls()
    }

    nonisolated deinit {
        stopped = true
        holdTask?.cancel()
        hideTask?.cancel()
        if let observer { player.removeTimeObserver(observer) }
        if let endToken { NotificationCenter.default.removeObserver(endToken) }
    }

    func endHoldIfNeeded() {
        if hold != nil { endHold() }
    }

    func startHold(_ direction: VideoSeek.Direction) {
        guard !stopped, hold == nil else { return }
        wasPlaying = player.rate != 0 || isPlaying
        hold = direction
        indicator = VideoSeek.indicator(direction, held: 0)
        hideTask?.cancel()
        showControls = false
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if direction == .forward {
            player.rate = Float(VideoSeek.forwardRate(held: 0))
        } else {
            player.pause()
        }
        let started = Date()
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(VideoSeek.rewindInterval * 1_000_000_000))
                guard !Task.isCancelled, let self, !self.stopped, self.hold == direction else { return }
                self.tickHold(direction, startedAt: started)
            }
        }
    }

    func endHold() {
        holdTask?.cancel()
        holdTask = nil
        let resume = wasPlaying
        hold = nil
        indicator = nil
        pendingSeek = nil
        seekInFlight = false
        player.pause()
        player.rate = 1
        let atEnd = duration > 0 && time >= duration - 0.05
        if resume && !atEnd {
            heldToEnd = false
            player.play()
            isPlaying = true
            scheduleHideControls()
        } else {
            isPlaying = false
            heldToEnd = atEnd
            if atEnd { pausedByUser = true }
            showControls = true
        }
    }

    /// The item played to the end. Keep going from the start unless he paused or a hold stopped there.
    private func playbackReachedEnd() {
        guard !stopped else { return }
        guard VideoSeek.loopsWhenPlaybackEnds(paused: pausedByUser, holding: hold != nil, heldToEnd: heldToEnd) else {
            isPlaying = false
            return
        }
        restartFromStart()
    }

    private func restartFromStart() {
        guard !stopped, !looping else { return }
        looping = true
        pendingSeek = nil
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self else { return }
                let keepGoing = VideoSeek.loopsWhenPlaybackEnds(
                    paused: self.pausedByUser, holding: self.hold != nil, heldToEnd: self.heldToEnd
                )
                self.looping = false
                guard !self.stopped, finished, keepGoing, self.player.currentItem != nil else { return }
                self.time = 0
                self.player.play()
                self.isPlaying = true
            }
        }
    }

    /// Stops the picture and sound while the delete confirmation is up.
    func pauseForPrompt() {
        guard !promptActive else { return }
        promptActive = true
        let playing = player.rate != 0 || isPlaying || looping
        promptWasPaused = !playing
        pausedByUser = true
        if playing {
            player.pause()
            isPlaying = false
        }
    }

    /// Cancel leaves playback as it was. Delete drops the resume so the file can be released.
    func endPrompt(resume: Bool) {
        guard promptActive else { return }
        promptActive = false
        guard resume, !promptWasPaused, player.currentItem != nil else {
            pausedByUser = true
            return
        }
        pausedByUser = false
        heldToEnd = false
        if duration > 0 && time >= duration - 0.05 {
            seek(to: 0)
            time = 0
        }
        player.play()
        isPlaying = true
        scheduleHideControls()
    }

    /// Lets go of the file so it can be moved out of the gallery. Playback does not restart.
    func prepareForDeletion() {
        endPrompt(resume: false)
        pausedByUser = true
        heldToEnd = true
        looping = false
        holdTask?.cancel()
        holdTask = nil
        hold = nil
        indicator = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    func jump(_ direction: VideoSeek.Direction) {
        let next = VideoSeek.jumped(from: currentTime(), direction: direction, duration: knownDuration())
        seek(to: next)
        time = next
    }

    func togglePlay() {
        heldToEnd = false
        if player.rate != 0 || isPlaying {
            player.pause()
            isPlaying = false
            pausedByUser = true
            hideTask?.cancel()
            showControls = true
        } else {
            pausedByUser = false
            if duration > 0 && time >= duration - 0.05 {
                seek(to: 0)
                time = 0
            }
            player.play()
            isPlaying = true
            scheduleHideControls()
        }
    }

    func toggleControls() {
        showControls.toggle()
        if showControls && isPlaying {
            scheduleHideControls()
        } else if !showControls {
            hideTask?.cancel()
        }
    }

    func updateDismiss(_ drag: CGFloat) {
        dismissDrag = max(0, drag)
    }

    func finishDismiss(drag: CGFloat, predicted: CGFloat) {
        if drag > 120 || predicted > 300 {
            onCloseIfNeeded()
        } else {
            withAnimation(.spring(duration: 0.25)) { dismissDrag = 0 }
        }
    }

    /// Set by the body so swipe-to-close can call the view's `onClose`.
    var onCloseIfNeeded: () -> Void = {}

    private func tickHold(_ direction: VideoSeek.Direction, startedAt: Date) {
        let held = Date().timeIntervalSince(startedAt)
        indicator = VideoSeek.indicator(direction, held: held)
        switch direction {
        case .forward:
            if duration > 0, currentTime() >= duration - 0.02 {
                player.pause()
                time = duration
                return
            }
            player.rate = Float(VideoSeek.forwardRate(held: held))
        case .backward:
            let next = VideoSeek.rewound(from: currentTime(), held: held, duration: knownDuration())
            time = next
            seek(to: next)
        }
    }

    private func currentTime() -> TimeInterval {
        let t = player.currentTime()
        return t.isNumeric ? t.seconds : time
    }

    private func knownDuration() -> TimeInterval {
        if let d = player.currentItem?.duration, d.isNumeric, d.seconds > 0 { return d.seconds }
        return duration
    }

    private func seek(to seconds: TimeInterval) {
        guard !stopped else { return }
        let target = VideoSeek.clamped(time: seconds, duration: knownDuration())
        if seekInFlight {
            pendingSeek = target
            return
        }
        seekInFlight = true
        let t = CMTime(seconds: target, preferredTimescale: 600)
        let tol = CMTime(seconds: 0.08, preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.seekInFlight = false
                if let pending = self.pendingSeek {
                    self.pendingSeek = nil
                    self.seek(to: pending)
                }
            }
        }
    }

    private func scheduleHideControls() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self, self.hold == nil, self.isPlaying else { return }
            self.showControls = false
        }
    }
}

private struct SeekableVideoPlayerBody: View {
    @ObservedObject var controller: VideoSeekController
    var onClose: () -> Void
    var onZoomed: (Bool) -> Void
    var deleteTrigger: VideoDeleteTrigger?
    @State private var zoom = VideoZoom.Transform.identity
    @State private var releaseToken = 0

    var body: some View {
        ZStack {
            // Fades as the video is pulled down, so the page it was opened from shows through
            // (its full-screen cover has a clear background).
            Color.black
                .opacity(VideoSeek.dismissBackdropOpacity(drag: Double(controller.dismissDrag)))
                .ignoresSafeArea()
            PlayerLayerView(player: controller.player)
                .scaleEffect(CGFloat(zoom.scale), anchor: .center)
                .offset(x: CGFloat(zoom.offset.x), y: CGFloat(zoom.offset.y) + (zoom.isZoomed ? 0 : controller.dismissDrag))
                .ignoresSafeArea()
            SeekTouchView(
                onHoldStart: { controller.startHold($0) },
                onHoldEnd: { controller.endHold() },
                onTap: { controller.toggleControls() },
                onZoom: { transform, animated in setZoom(transform, animated: animated) },
                zoom: { zoom },
                onDismissChanged: { controller.updateDismiss($0) },
                onDismissEnded: { drag, predicted in controller.finishDismiss(drag: drag, predicted: predicted) }
            )
            .ignoresSafeArea()
            if let label = controller.indicator {
                seekBadge(label)
                    .offset(y: controller.dismissDrag)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            bottomChrome.opacity(controller.dismissDrag > 0 ? 0 : 1)
        }
        .statusBarHidden()
        .onAppear {
            controller.onCloseIfNeeded = onClose
            claimDelete()
        }
        .onDisappear {
            deleteTrigger?.resign(releaseToken)
            controller.endHoldIfNeeded()
            controller.onCloseIfNeeded = {}
            zoom = .identity
            onZoomed(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Video")
        .accessibilityActions {
            Button("Go back 10 seconds") { controller.jump(.backward) }
            Button("Skip ahead 10 seconds") { controller.jump(.forward) }
        }
    }

    @ViewBuilder private var bottomChrome: some View {
        VStack(spacing: 10) {
            if controller.hold != nil || controller.showControls {
                progressBar
            }
            if controller.showControls, controller.hold == nil {
                HStack(spacing: 16) {
                    Button(action: controller.togglePlay) {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")
                    Text("\(clock(controller.time))  /  \(clock(controller.duration))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                }
                .padding(.horizontal, 20)
            }
        }
        .padding(.bottom, 28)
        .allowsHitTesting(controller.showControls && controller.hold == nil)
    }

    private var progressBar: some View {
        GeometryReader { geo in
            let filled = geo.size.width * VideoSeek.progress(time: controller.time, duration: controller.duration)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(.white.opacity(0.9)).frame(width: max(0, filled))
            }
        }
        .frame(height: 3)
        .padding(.horizontal, 20)
        .accessibilityHidden(true)
    }

    private func seekBadge(_ label: String) -> some View {
        Text(label)
            .font(.title2.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.black.opacity(0.45), in: .capsule)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: badgeAlignment)
            .padding(.horizontal, 28)
            .padding(.bottom, 80)
            .accessibilityHidden(true)
    }

    private func claimDelete() {
        guard let deleteTrigger else { return }
        releaseToken = deleteTrigger.claim(
            pause: { [controller] in controller.pauseForPrompt() },
            resume: { [controller] in controller.endPrompt(resume: true) },
            release: { [controller] in
                controller.endPrompt(resume: false)
                controller.prepareForDeletion()
            }
        )
    }

    private func setZoom(_ transform: VideoZoom.Transform, animated: Bool) {
        if animated {
            withAnimation(.spring(duration: 0.3)) { zoom = transform }
        } else {
            zoom = transform
        }
        onZoomed(transform.isZoomed)
    }

    private var badgeAlignment: Alignment {
        switch controller.hold {
        case .forward: .trailing
        case .backward: .leading
        case nil: .center
        }
    }

    private func clock(_ t: TimeInterval) -> String {
        let s = Int(max(0, t).rounded(.down))
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }
}

/// AVPlayer shown aspect-fit, filling its container.
private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.isUserInteractionEnabled = false
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

/// Raw touches so a short tap, a press-and-hold, a pinch, a pan, a double-tap, and a downward
/// swipe don't fight each other. The middle third never starts a seek. Two fingers zoom. While
/// zoomed, one finger pans and does not seek.
private struct SeekTouchView: UIViewRepresentable {
    var onHoldStart: (VideoSeek.Direction) -> Void
    var onHoldEnd: () -> Void
    var onTap: () -> Void
    var onZoom: (VideoZoom.Transform, Bool) -> Void
    var zoom: () -> VideoZoom.Transform
    var onDismissChanged: (CGFloat) -> Void
    var onDismissEnded: (CGFloat, CGFloat) -> Void

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.installGestures()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        view.semanticContentAttribute = .forceLeftToRight
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) {
        view.onHoldStart = onHoldStart
        view.onHoldEnd = onHoldEnd
        view.onTap = onTap
        view.onZoom = onZoom
        view.zoom = zoom
        view.onDismissChanged = onDismissChanged
        view.onDismissEnded = onDismissEnded
    }

    static func dismantleUIView(_ view: TouchView, coordinator: ()) {
        view.cancelAll()
    }

    final class TouchView: UIView, UIGestureRecognizerDelegate {
        var onHoldStart: (VideoSeek.Direction) -> Void = { _ in }
        var onHoldEnd: () -> Void = {}
        var onTap: () -> Void = {}
        var onZoom: (VideoZoom.Transform, Bool) -> Void = { _, _ in }
        var zoom: () -> VideoZoom.Transform = { .identity }
        var onDismissChanged: (CGFloat) -> Void = { _ in }
        var onDismissEnded: (CGFloat, CGFloat) -> Void = { _, _ in }

        private let holdGesture = UILongPressGestureRecognizer()
        private let panGesture = UIPanGestureRecognizer()
        private let pinchGesture = UIPinchGestureRecognizer()
        private let singleTap = UITapGestureRecognizer()
        private let doubleTap = UITapGestureRecognizer()
        private var holdDirection: VideoSeek.Direction?
        private var holdStart: CGPoint = .zero
        private var dismissingHold = false
        private var pinchBase = VideoZoom.Transform.identity
        private var pinchAnchor = VideoZoom.Point.zero
        private var panOrigin = VideoZoom.Point.zero

        func installGestures() {
            holdGesture.addTarget(self, action: #selector(hold(_:)))
            holdGesture.minimumPressDuration = VideoSeek.holdDelay
            holdGesture.allowableMovement = CGFloat(VideoSeek.moveSlop)
            holdGesture.cancelsTouchesInView = false
            holdGesture.delegate = self
            panGesture.addTarget(self, action: #selector(pan(_:)))
            panGesture.cancelsTouchesInView = false
            panGesture.delegate = self
            pinchGesture.addTarget(self, action: #selector(pinch(_:)))
            pinchGesture.delegate = self
            doubleTap.addTarget(self, action: #selector(doubleTapped(_:)))
            doubleTap.numberOfTapsRequired = 2
            singleTap.addTarget(self, action: #selector(singleTapped))
            singleTap.require(toFail: doubleTap)
            singleTap.require(toFail: holdGesture)
            for gesture in [holdGesture, panGesture, pinchGesture, singleTap, doubleTap] as [UIGestureRecognizer] {
                addGestureRecognizer(gesture)
            }
        }

        func cancelAll() {
            if holdDirection != nil { onHoldEnd() }
            if dismissingHold { onDismissEnded(0, 0) }
            holdDirection = nil
            dismissingHold = false
        }

        /// A clearly sideways drag is left for the gallery pager. This pan only dismisses, or pans while zoomed.
        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            if gesture === holdGesture { return !zoom().isZoomed }
            guard gesture === panGesture else { return true }
            let t = panGesture.translation(in: self)
            if zoom().isZoomed { return true }
            if MediaStrip.turnsPage(dx: Double(t.x), dy: Double(t.y), zoomed: false, minimum: 8) { return false }
            return t.y > abs(t.x) && t.y > 8
        }

        @objc private func hold(_ gesture: UILongPressGestureRecognizer) {
            let point = gesture.location(in: self)
            switch gesture.state {
            case .began:
                let zone = VideoSeek.zone(x: Double(point.x), width: Double(bounds.width))
                guard let direction = VideoSeek.direction(for: zone), !zoom().isZoomed else { return }
                holdDirection = direction
                holdStart = point
                dismissingHold = false
                onHoldStart(direction)
            case .changed:
                let dx = point.x - holdStart.x
                let dy = point.y - holdStart.y
                if !dismissingHold, VideoSeek.holdBecomesDismiss(dx: Double(dx), dy: Double(dy)) {
                    dismissingHold = true
                    onHoldEnd()
                    holdDirection = nil
                    onDismissChanged(max(0, dy))
                } else if dismissingHold {
                    onDismissChanged(max(0, dy))
                }
            case .ended, .cancelled, .failed:
                if dismissingHold {
                    let dy = point.y - holdStart.y
                    onDismissEnded(max(0, dy), max(0, dy))
                } else if holdDirection != nil {
                    onHoldEnd()
                }
                holdDirection = nil
                dismissingHold = false
            default:
                break
            }
        }

        @objc private func pan(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: self)
            let viewport = VideoZoom.Size(width: Double(bounds.width), height: Double(bounds.height))
            if zoom().isZoomed {
                if gesture.state == .began { panOrigin = zoom().offset }
                let moved = VideoZoom.pan(
                    startOffset: panOrigin,
                    translation: VideoZoom.Point(x: Double(translation.x), y: Double(translation.y)),
                    scale: zoom().scale, viewport: viewport
                )
                onZoom(VideoZoom.Transform(scale: zoom().scale, offset: moved), false)
                return
            }
            switch gesture.state {
            case .changed:
                onDismissChanged(max(0, translation.y))
            case .ended, .cancelled, .failed:
                let velocity = gesture.velocity(in: self)
                onDismissEnded(max(0, translation.y), translation.y + velocity.y * 0.25)
            default:
                break
            }
        }

        @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
            let viewport = VideoZoom.Size(width: Double(bounds.width), height: Double(bounds.height))
            let finger = gesture.location(in: self)
            if gesture.state == .began {
                if holdDirection != nil { onHoldEnd(); holdDirection = nil }
                pinchBase = zoom()
                pinchAnchor = VideoZoom.Point(x: Double(finger.x), y: Double(finger.y))
            }
            let now = VideoZoom.Point(x: Double(finger.x), y: Double(finger.y))
            let next = VideoZoom.pinch(start: pinchBase, magnification: Double(gesture.scale),
                                       startCentroid: pinchAnchor, centroid: now, viewport: viewport)
            onZoom(next, false)
            if gesture.state == .ended || gesture.state == .cancelled, !next.isZoomed {
                onZoom(.identity, true)
            }
        }

        @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
            let point = gesture.location(in: self)
            let viewport = VideoZoom.Size(width: Double(bounds.width), height: Double(bounds.height))
            let next = VideoZoom.toggled(current: zoom(), at: VideoZoom.Point(x: Double(point.x), y: Double(point.y)), viewport: viewport)
            onZoom(next, true)
        }

        @objc private func singleTapped() { onTap() }
    }
}

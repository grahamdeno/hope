import SwiftUI
import UIKit
import AVFoundation
import HopeCore

/// Full-screen video with press-and-hold seek on the sides (right to go forward, left to go back),
/// a short tap to pause or play (a play or pause mark flashes in the middle; the controls show while
/// paused), and swipe down to close. Pinch zooms from 1x to 4x
/// under the fingers, a one-finger drag pans while zoomed, and a double-tap toggles 1x and 2x at
/// the tapped point. At 1x a drag or hold seeks as before. The 10-second jump stays on the
/// accessibility actions. A Fill screen button by the clock zooms a landscape video on its center
/// to fill the screen top to bottom (kept until he taps Fit). With `slideZoom` (Found, his request) a
/// one-finger slide sideways zooms continuously: right zooms in, left zooms out, tied to the finger
/// (`VideoZoom.Slide`); a drag that starts up or down pans while zoomed. No share, save, AirPlay or sound effects. Used by every full-screen
/// video viewer; inline looping videos in the chat are a different view and stay unchanged.
struct SeekableVideoPlayer: View {
    let player: AVPlayer
    var onClose: () -> Void
    /// How far the video is pulled down for swipe-to-close (0 at rest), so the presenter can fade
    /// its own chrome, like a close button, along with it.
    var onDismissDrag: (CGFloat) -> Void
    /// True while pinched in, so a gallery pager stops turning pages.
    var onZoomed: (Bool) -> Void
    /// False in a vertical pager (Found), where up and down turn the pages: a plain swipe down
    /// then doesn't close (press and hold, then pull down, still does).
    var swipeDownCloses: Bool
    /// A sideways slide zooms (right in, left out). Only where sideways drags turn no pages.
    var slideZoom: Bool
    @StateObject private var controller: VideoSeekController

    init(player: AVPlayer, onClose: @escaping () -> Void, onDismissDrag: @escaping (CGFloat) -> Void = { _ in },
         onZoomed: @escaping (Bool) -> Void = { _ in }, swipeDownCloses: Bool = true, slideZoom: Bool = false) {
        self.player = player
        self.onClose = onClose
        self.onDismissDrag = onDismissDrag
        self.onZoomed = onZoomed
        self.swipeDownCloses = swipeDownCloses
        self.slideZoom = slideZoom
        _controller = StateObject(wrappedValue: VideoSeekController(player: player))
    }

    var body: some View {
        SeekableVideoPlayerBody(controller: controller, onClose: onClose, onZoomed: onZoomed, swipeDownCloses: swipeDownCloses,
                                slideZoom: slideZoom)
            .onChange(of: controller.dismissDrag) { _, drag in onDismissDrag(drag) }
    }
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
    /// The play or pause mark that flashes in the middle after a tap.
    @Published var flash: String?
    /// A sideways drag along the bottom strip is moving through the video (his request).
    @Published var scrubbing = false
    private var scrubWasPlaying = false

    private var wasPlaying = false
    nonisolated(unsafe) private var observer: Any?
    nonisolated(unsafe) private var endToken: NSObjectProtocol?
    nonisolated(unsafe) private var holdTask: Task<Void, Never>?
    nonisolated(unsafe) private var hideTask: Task<Void, Never>?
    nonisolated(unsafe) private var flashTask: Task<Void, Never>?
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
                if self.hold == nil { self.isPlaying = playing }
            }
        }
        if let item = player.currentItem {
            endToken = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.isPlaying = false
                }
            }
        }
        scheduleHideControls()
    }

    nonisolated deinit {
        stopped = true
        holdTask?.cancel()
        hideTask?.cancel()
        flashTask?.cancel()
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
            player.play()
            isPlaying = true
            scheduleHideControls()
        } else {
            isPlaying = false
            showControls = true
        }
    }

    /// Starts scrubbing: the video pauses, the bar and time show, and the frame follows the finger.
    /// False when the length isn't known yet (nothing to scrub).
    func beginScrub() -> Bool {
        guard !stopped, hold == nil, knownDuration() > 0 else { return false }
        scrubWasPlaying = player.rate != 0 || isPlaying
        player.pause()
        scrubbing = true
        hideTask?.cancel()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return true
    }

    func scrub(x: Double, width: Double) {
        guard scrubbing else { return }
        let target = VideoSeek.scrubTime(x: x, width: width, duration: knownDuration())
        time = target
        indicator = "\(VideoSeek.clock(target))  /  \(VideoSeek.clock(knownDuration()))"
        seek(to: target)
    }

    /// Lets go: playback carries on from the new spot if it was playing.
    func endScrub() {
        guard scrubbing else { return }
        scrubbing = false
        indicator = nil
        let atEnd = duration > 0 && time >= duration - 0.05
        if scrubWasPlaying && !atEnd {
            player.play()
            isPlaying = true
            scheduleHideControls()
        } else {
            isPlaying = false
            showControls = true
        }
    }

    func jump(_ direction: VideoSeek.Direction) {
        let next = VideoSeek.jumped(from: currentTime(), direction: direction, duration: knownDuration())
        seek(to: next)
        time = next
    }

    func togglePlay() {
        if player.rate != 0 || isPlaying {
            player.pause()
            isPlaying = false
            hideTask?.cancel()
            showControls = true
        } else {
            if duration > 0 && time >= duration - 0.05 {
                seek(to: 0)
                time = 0
            }
            player.play()
            isPlaying = true
            scheduleHideControls()
        }
    }

    /// A short tap on the video: pause or play, with a brief mark in the middle.
    func tapToggle() {
        guard hold == nil else { return }
        togglePlay()
        flash = isPlaying ? "play.fill" : "pause.fill"
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.flash = nil }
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
            guard !Task.isCancelled, let self, self.hold == nil, !self.scrubbing, self.isPlaying else { return }
            self.showControls = false
        }
    }
}

private struct SeekableVideoPlayerBody: View {
    @ObservedObject var controller: VideoSeekController
    var onClose: () -> Void
    var onZoomed: (Bool) -> Void
    var swipeDownCloses = true
    var slideZoom = false
    @State private var zoom = VideoZoom.Transform.identity
    /// Fill the screen (his request): a landscape video is zoomed on its center until it fills the
    /// screen top to bottom (aspect fill). Kept for every video until he taps it again.
    @AppStorage("videoFillScreen") private var fillScreen = false

    var body: some View {
        ZStack {
            // Fades as the video is pulled down, so the page it was opened from shows through
            // (its full-screen cover has a clear background).
            Color.black
                .opacity(VideoSeek.dismissBackdropOpacity(drag: Double(controller.dismissDrag)))
                .ignoresSafeArea()
            PlayerLayerView(player: controller.player, fill: fillScreen)
                .scaleEffect(CGFloat(zoom.scale), anchor: .center)
                .offset(x: CGFloat(zoom.offset.x), y: CGFloat(zoom.offset.y) + (zoom.isZoomed ? 0 : controller.dismissDrag))
                .ignoresSafeArea()
            SeekTouchView(
                onHoldStart: { controller.startHold($0) },
                onHoldEnd: { controller.endHold() },
                onTap: { controller.tapToggle() },
                onScrubStart: { controller.beginScrub() },
                onScrub: { controller.scrub(x: $0, width: $1) },
                onScrubEnd: { controller.endScrub() },
                onZoom: { transform, animated in setZoom(transform, animated: animated) },
                zoom: { zoom },
                swipeDownCloses: swipeDownCloses,
                slideZoom: slideZoom,
                onDismissChanged: { controller.updateDismiss($0) },
                onDismissEnded: { drag, predicted in controller.finishDismiss(drag: drag, predicted: predicted) }
            )
            .ignoresSafeArea()
            if let mark = controller.flash {
                Image(systemName: mark)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .background(.black.opacity(0.45), in: Circle())
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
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
            OrientationLock.videoAppeared()
        }
        .onDisappear {
            OrientationLock.videoDisappeared()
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
            if controller.hold != nil || controller.showControls || controller.scrubbing {
                progressBar
            }
            if controller.showControls, controller.hold == nil, !controller.scrubbing {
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
                    Button {
                        fillScreen.toggle()
                    } label: {
                        Image(systemName: fillScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(fillScreen ? "Fit to screen" : "Fill screen")
                }
                .padding(.horizontal, 20)
            }
        }
        .padding(.bottom, 28)
        .allowsHitTesting(controller.showControls && controller.hold == nil && !controller.scrubbing)
    }

    private var progressBar: some View {
        GeometryReader { geo in
            let filled = geo.size.width * VideoSeek.progress(time: controller.time, duration: controller.duration)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(.white.opacity(0.9)).frame(width: max(0, filled))
            }
            .frame(height: controller.scrubbing ? 7 : 3)
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 7)
        .padding(.horizontal, CGFloat(VideoSeek.scrubInset))
        .animation(.easeOut(duration: 0.15), value: controller.scrubbing)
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
    /// Aspect fill (zoomed on the center, edges cropped) instead of aspect fit.
    var fill = false

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        view.isUserInteractionEnabled = false
        view.clipsToBounds = true
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if view.playerLayer.videoGravity != gravity {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.25)
            view.playerLayer.videoGravity = gravity
            CATransaction.commit()
        }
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
    var onScrubStart: () -> Bool
    var onScrub: (Double, Double) -> Void
    var onScrubEnd: () -> Void
    var onZoom: (VideoZoom.Transform, Bool) -> Void
    var zoom: () -> VideoZoom.Transform
    var swipeDownCloses = true
    var slideZoom = false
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
        view.onScrubStart = onScrubStart
        view.onScrub = onScrub
        view.onScrubEnd = onScrubEnd
        view.onZoom = onZoom
        view.zoom = zoom
        view.swipeDownCloses = swipeDownCloses
        view.slideZoom = slideZoom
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
        var onScrubStart: () -> Bool = { false }
        var onScrub: (Double, Double) -> Void = { _, _ in }
        var onScrubEnd: () -> Void = {}
        var onZoom: (VideoZoom.Transform, Bool) -> Void = { _, _ in }
        var zoom: () -> VideoZoom.Transform = { .identity }
        var swipeDownCloses = true
        var slideZoom = false
        var onDismissChanged: (CGFloat) -> Void = { _ in }
        var onDismissEnded: (CGFloat, CGFloat) -> Void = { _, _ in }

        private let holdGesture = UILongPressGestureRecognizer()
        private let panGesture = UIPanGestureRecognizer()
        private let pinchGesture = UIPinchGestureRecognizer()
        private let singleTap = UITapGestureRecognizer()
        private let doubleTap = UITapGestureRecognizer()
        private var holdDirection: VideoSeek.Direction?
        private var holdStart: CGPoint = .zero
        /// A hold that moved: thumb zoom (right or up zooms in, left or down zooms out) instead of seeking.
        private var zoomingHold = false
        /// The hold's zoom slides sideways (else up and down).
        private var holdZoomSideways = false
        /// The zoom that follows the finger, during a held zoom or a sideways slide.
        private var slide: VideoZoom.Slide?
        /// This one-finger drag zooms (it started sideways) instead of panning or closing.
        private var panZooms = false
        /// This one-finger drag started sideways in the bottom strip: it scrubs the timeline.
        private var panScrubs = false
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
            holdDirection = nil
            zoomingHold = false
            slide = nil
            panZooms = false
            if panScrubs { onScrubEnd() }
            panScrubs = false
        }

        private var viewport: VideoZoom.Size {
            VideoZoom.Size(width: Double(bounds.width), height: Double(bounds.height))
        }

        /// Lets the pager's own scroll wait until this view has decided: a sideways slide zooms
        /// here, anything else goes to the pager as before.
        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            // Every pager waits, so a sideways drag along the bottom strip can scrub even in a
            // sideways pager; anything this pan doesn't take goes to the pager as before.
            gesture === panGesture && other is UIPanGestureRecognizer && other.view is UIScrollView
        }

        /// A clearly sideways drag is left for the gallery pager. This pan only dismisses, or pans while zoomed.
        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            if gesture === holdGesture {
                // The bottom strip is for scrubbing: no press-and-hold seek or thumb zoom starts there.
                return !VideoSeek.inScrubBand(y: Double(gesture.location(in: self).y), height: Double(bounds.height))
            }
            guard gesture === panGesture else { return true }
            let t = panGesture.translation(in: self)
            let startY = panGesture.location(in: self).y - t.y
            panScrubs = false
            if VideoSeek.inScrubBand(y: Double(startY), height: Double(bounds.height)),
               VideoSeek.scrubStarts(dx: Double(t.x), dy: Double(t.y)) {
                panZooms = false
                panScrubs = true
                return true
            }
            panZooms = slideZoom && VideoZoom.slideZoomStarts(dx: Double(t.x), dy: Double(t.y))
            if panZooms { return true }
            if zoom().isZoomed { return true }
            // In a vertical pager a plain drag belongs to the pager.
            if !swipeDownCloses { return false }
            if MediaStrip.turnsPage(dx: Double(t.x), dy: Double(t.y), zoomed: false, minimum: 8) { return false }
            return t.y > abs(t.x) && t.y > 8
        }

        /// Press and hold: on the sides it seeks (left back, right forward) while not zoomed. Moving
        /// the thumb up or down during the hold zooms instead (his request): up zooms in, down zooms
        /// out, around the spot he pressed, 1x to 4x. A quick swipe never starts a hold.
        @objc private func hold(_ gesture: UILongPressGestureRecognizer) {
            let point = gesture.location(in: self)
            switch gesture.state {
            case .began:
                holdStart = point
                zoomingHold = false
                slide = nil
                let zone = VideoSeek.zone(x: Double(point.x), width: Double(bounds.width))
                guard let direction = VideoSeek.direction(for: zone), !zoom().isZoomed else { return }
                holdDirection = direction
                onHoldStart(direction)
            case .changed:
                let dx = point.x - holdStart.x
                let dy = point.y - holdStart.y
                if !zoomingHold {
                    let sideways = abs(dx) > CGFloat(VideoZoom.thumbZoomDistance)
                        && VideoZoom.slideZoomStarts(dx: Double(dx), dy: Double(dy))
                    if sideways || VideoZoom.thumbZoomStarts(dx: Double(dx), dy: Double(dy)) {
                        zoomingHold = true
                        holdZoomSideways = sideways
                        if holdDirection != nil { onHoldEnd(); holdDirection = nil }
                        // Measured from where the zoom starts, so it begins at the current scale with no jump.
                        slide = VideoZoom.Slide(base: zoom(), anchor: VideoZoom.Point(x: Double(holdStart.x), y: Double(holdStart.y)),
                                                position: Double(sideways ? point.x : -point.y))
                    }
                }
                if zoomingHold, var current = slide {
                    let next = current.move(to: Double(holdZoomSideways ? point.x : -point.y), viewport: viewport)
                    slide = current
                    onZoom(next, false)
                }
            case .ended, .cancelled, .failed:
                if zoomingHold {
                    if !zoom().isZoomed { onZoom(.identity, true) }
                } else if holdDirection != nil {
                    onHoldEnd()
                }
                holdDirection = nil
                zoomingHold = false
                slide = nil
            default:
                break
            }
        }

        @objc private func pan(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: self)
            if panScrubs {
                let finger = gesture.location(in: self)
                switch gesture.state {
                case .began:
                    if onScrubStart() {
                        onScrub(Double(finger.x), Double(bounds.width))
                    } else {
                        panScrubs = false
                    }
                case .changed:
                    onScrub(Double(finger.x), Double(bounds.width))
                case .ended, .cancelled, .failed:
                    onScrubEnd()
                    panScrubs = false
                default:
                    break
                }
                return
            }
            if panZooms {
                let finger = gesture.location(in: self)
                switch gesture.state {
                case .began:
                    // The zoom stays on the spot first touched; it carries on from the current scale.
                    let touched = VideoZoom.Point(x: Double(finger.x - translation.x), y: Double(finger.y - translation.y))
                    slide = VideoZoom.Slide(base: zoom(), anchor: touched, position: Double(finger.x))
                case .changed:
                    if var current = slide {
                        let next = current.move(to: Double(finger.x), viewport: viewport)
                        slide = current
                        onZoom(next, false)
                    }
                case .ended, .cancelled, .failed:
                    if !zoom().isZoomed { onZoom(.identity, true) }
                    slide = nil
                    panZooms = false
                default:
                    break
                }
                return
            }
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

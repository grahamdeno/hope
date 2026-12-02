import SwiftUI
import UIKit
import AVFoundation
import HopeCore

/// Full-screen video with press-and-hold seek on the sides (right to go forward, left to go back),
/// a short tap to show or hide the controls, and swipe down to close. Pinch zooms from 1x to 4x
/// under the fingers, a one-finger drag pans while zoomed, and a double-tap toggles 1x and 2x at
/// the tapped point. At 1x a drag or hold seeks as before. The 10-second jump stays on the
/// accessibility actions. No share, save, AirPlay or sound effects. Used by every full-screen
/// video viewer; inline looping videos in the chat are a different view and stay unchanged.
struct SeekableVideoPlayer: View {
    let player: AVPlayer
    var onClose: () -> Void
    /// How far the video is pulled down for swipe-to-close (0 at rest), so the presenter can fade
    /// its own chrome, like a close button, along with it.
    var onDismissDrag: (CGFloat) -> Void
    @StateObject private var controller: VideoSeekController

    init(player: AVPlayer, onClose: @escaping () -> Void, onDismissDrag: @escaping (CGFloat) -> Void = { _ in }) {
        self.player = player
        self.onClose = onClose
        self.onDismissDrag = onDismissDrag
        _controller = StateObject(wrappedValue: VideoSeekController(player: player))
    }

    var body: some View {
        SeekableVideoPlayerBody(controller: controller, onClose: onClose)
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

    private var wasPlaying = false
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
    @State private var zoom = VideoZoom.Transform.identity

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
        .onAppear { controller.onCloseIfNeeded = onClose }
        .onDisappear {
            controller.endHoldIfNeeded()
            controller.onCloseIfNeeded = {}
            zoom = .identity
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

    private func setZoom(_ transform: VideoZoom.Transform, animated: Bool) {
        if animated {
            withAnimation(.spring(duration: 0.3)) { zoom = transform }
        } else {
            zoom = transform
        }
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

    final class TouchView: UIView {
        var onHoldStart: (VideoSeek.Direction) -> Void = { _ in }
        var onHoldEnd: () -> Void = {}
        var onTap: () -> Void = {}
        var onZoom: (VideoZoom.Transform, Bool) -> Void = { _, _ in }
        var zoom: () -> VideoZoom.Transform = { .identity }
        var onDismissChanged: (CGFloat) -> Void = { _ in }
        var onDismissEnded: (CGFloat, CGFloat) -> Void = { _, _ in }

        private enum Mode { case idle, possible, holding, dismissing, pinching, panning }
        private var mode: Mode = .idle
        private var start: CGPoint = .zero
        private var startTime: Date = .distantPast
        private var holdWork: DispatchWorkItem?
        private var tapWork: DispatchWorkItem?
        private var pendingTap = false
        private var pinchStart = VideoZoom.Transform.identity
        private var pinchCentroid = VideoZoom.Point.zero
        private var pinchSpan: Double = 1

        func cancelAll() {
            holdWork?.cancel()
            holdWork = nil
            tapWork?.cancel()
            tapWork = nil
            pendingTap = false
            if mode == .holding { onHoldEnd() }
            if mode == .dismissing { onDismissEnded(0, 0) }
            mode = .idle
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            let down = living(event)
            if down.count >= 2 {
                beginPinch(down)
                return
            }
            guard let touch = touches.first, mode != .pinching else { return }
            start = touch.location(in: self)
            startTime = Date()
            pinchStart = zoom()
            mode = .possible
            guard !zoom().isZoomed else { return }
            let zone = VideoSeek.zone(x: Double(start.x), width: Double(bounds.width))
            if let direction = VideoSeek.direction(for: zone) {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.mode == .possible, !self.zoom().isZoomed else { return }
                    self.mode = .holding
                    self.cancelPendingTap()
                    self.onHoldStart(direction)
                }
                holdWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + VideoSeek.holdDelay, execute: work)
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            let down = living(event)
            if down.count >= 2 {
                if mode != .pinching { beginPinch(down) }
                updatePinch(down)
                return
            }
            guard let touch = touches.first, mode != .pinching else { return }
            let loc = touch.location(in: self)
            let dx = loc.x - start.x
            let dy = loc.y - start.y
            switch mode {
            case .possible:
                if hypot(dx, dy) > CGFloat(VideoSeek.moveSlop) {
                    holdWork?.cancel()
                    holdWork = nil
                    cancelPendingTap()
                    if zoom().isZoomed {
                        mode = .panning
                        applyPan(dx: dx, dy: dy)
                    } else if VideoSeek.startsDismiss(dx: Double(dx), dy: Double(dy)) {
                        mode = .dismissing
                        onDismissChanged(max(0, dy))
                    } else {
                        mode = .idle
                    }
                }
            case .holding:
                // A press on a side that then clearly drags down was meant as swipe-to-close: stop
                // seeking (playback goes back to how it was) and follow the finger down instead.
                if VideoSeek.holdBecomesDismiss(dx: Double(dx), dy: Double(dy)) {
                    mode = .dismissing
                    onHoldEnd()
                    onDismissChanged(max(0, dy))
                }
            case .dismissing:
                onDismissChanged(max(0, dy))
            case .panning:
                applyPan(dx: dx, dy: dy)
            case .pinching, .idle:
                break
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            let down = living(event)
            if mode == .pinching {
                if down.count >= 2 {
                    updatePinch(down)
                    return
                }
                finishPinch()
                if let rest = down.first, zoom().isZoomed {
                    pinchStart = zoom()
                    start = rest.location(in: self)
                    startTime = Date()
                    mode = .possible
                } else {
                    mode = .idle
                }
                return
            }
            holdWork?.cancel()
            holdWork = nil
            let loc = touches.first?.location(in: self) ?? start
            let dy = loc.y - start.y
            let elapsed = Date().timeIntervalSince(startTime)
            let velocity = elapsed > 0.001 ? Double(dy) / elapsed : 0
            let predicted = CGFloat(Double(dy) + velocity * 0.25)
            switch mode {
            case .holding:
                mode = .idle
                onHoldEnd()
            case .dismissing:
                mode = .idle
                onDismissEnded(max(0, dy), predicted)
            case .panning:
                mode = .idle
            case .possible:
                mode = .idle
                handleTap(at: start)
            case .idle, .pinching:
                break
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            holdWork?.cancel()
            holdWork = nil
            if mode == .holding { onHoldEnd() }
            if mode == .dismissing { onDismissEnded(0, 0) }
            if mode == .pinching { finishPinch() }
            mode = .idle
        }

        private func beginPinch(_ touches: [UITouch]) {
            holdWork?.cancel()
            holdWork = nil
            if mode == .holding { onHoldEnd() }
            if mode == .dismissing { onDismissEnded(0, 0) }
            cancelPendingTap()
            mode = .pinching
            pinchStart = zoom()
            pinchCentroid = centroid(touches)
            pinchSpan = max(1, span(touches))
        }

        private func updatePinch(_ touches: [UITouch]) {
            let next = VideoZoom.pinch(
                start: pinchStart, magnification: span(touches) / pinchSpan,
                startCentroid: pinchCentroid, centroid: centroid(touches),
                viewport: VideoZoom.Size(width: Double(bounds.width), height: Double(bounds.height))
            )
            onZoom(next, false)
        }

        private func finishPinch() {
            if !zoom().isZoomed { onZoom(.identity, true) }
        }

        private func applyPan(dx: CGFloat, dy: CGFloat) {
            let current = zoom()
            let moved = VideoZoom.pan(
                startOffset: pinchStart.offset,
                translation: VideoZoom.Point(x: Double(dx), y: Double(dy)),
                scale: current.scale,
                viewport: VideoZoom.Size(width: Double(bounds.width), height: Double(bounds.height))
            )
            onZoom(VideoZoom.Transform(scale: current.scale, offset: moved), false)
        }

        private func handleTap(at point: CGPoint) {
            if pendingTap {
                cancelPendingTap()
                let viewport = VideoZoom.Size(width: Double(bounds.width), height: Double(bounds.height))
                let next = VideoZoom.toggled(current: zoom(), at: VideoZoom.Point(x: Double(point.x), y: Double(point.y)), viewport: viewport)
                onZoom(next, true)
                return
            }
            pendingTap = true
            let work = DispatchWorkItem { [weak self] in
                self?.pendingTap = false
                self?.onTap()
            }
            tapWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }

        private func cancelPendingTap() {
            tapWork?.cancel()
            tapWork = nil
            pendingTap = false
        }

        private func living(_ event: UIEvent?) -> [UITouch] {
            (event?.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled }
        }

        private func centroid(_ touches: [UITouch]) -> VideoZoom.Point {
            guard !touches.isEmpty else { return .zero }
            let xs = touches.map { Double($0.location(in: self).x) }
            let ys = touches.map { Double($0.location(in: self).y) }
            return VideoZoom.Point(x: xs.reduce(0, +) / Double(touches.count), y: ys.reduce(0, +) / Double(touches.count))
        }

        private func span(_ touches: [UITouch]) -> Double {
            guard touches.count >= 2 else { return 1 }
            var best = 1.0
            for i in touches.indices {
                for j in touches.indices where j > i {
                    let a = touches[i].location(in: self)
                    let b = touches[j].location(in: self)
                    best = max(best, hypot(Double(a.x - b.x), Double(a.y - b.y)))
                }
            }
            return best
        }
    }
}

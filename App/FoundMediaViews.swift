import SwiftUI
import UIKit
import ImageIO
import AVFoundation
import UniformTypeIdentifiers
import HopeCore

/// Something he shared that she posted: a picture, a GIF (playing) or a video (playing silently on a
/// loop), with her line under it. Read from the app's own protected folder; tap to open full screen.
/// There is no share, save or export here: it never leaves Hope.
struct FoundMediaBubble: View {
    let message: ChatMessage
    let onOpen: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18).fill(Color(white: 0.12))
                    if let url = ChatController.foundURL(message), FileManager.default.fileExists(atPath: url.path) {
                        switch message.foundKind {
                        case .gif:
                            ChatGIFView(url: url)
                                .frame(width: 240, height: 240)
                        case .video:
                            LoopingVideoView(url: url)
                                .frame(width: 240, height: 240)
                                .overlay(alignment: .bottomTrailing) {
                                    Image(systemName: message.foundHasAudio ? "speaker.slash.fill" : "play.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.white)
                                        .padding(6)
                                        .background(.black.opacity(0.5), in: .circle)
                                        .padding(8)
                                        .accessibilityHidden(true)
                                }
                        default:
                            FoundStill(url: url)
                        }
                    } else {
                        Text("This is gone.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 240, height: 240)
                .clipShape(.rect(cornerRadius: 18))
                .contentShape(.rect(cornerRadius: 18))
                .onTapGesture(perform: onOpen)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(label)
                .accessibilityHint("Opens it full screen")
                if !message.text.isEmpty {
                    Text(message.text)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(white: 0.17), in: .rect(cornerRadius: 18))
                        .foregroundStyle(.white)
                        .frame(maxWidth: 240, alignment: .leading)
                }
            }
            Spacer(minLength: 48)
        }
    }

    private var label: String {
        switch message.foundKind {
        case .gif: "GIF she found"
        case .video: "Video she found"
        default: "Picture she found"
        }
    }
}

/// A still, read at bubble size off the main thread.
private struct FoundStill: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color(white: 0.12)
            }
        }
        .frame(width: 240, height: 240)
        .clipped()
        .task(id: url) {
            let url = url
            image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                          kCGImageSourceThumbnailMaxPixelSize: 720,
                      ] as CFDictionary) else { return nil }
                return UIImage(cgImage: thumb)
            }.value
        }
    }
}

/// A video playing silently on a loop, filling its frame. Mixes with whatever else is playing.
struct LoopingVideoView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.play(url)
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if view.url != url { view.play(url) }
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.stop()
    }

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        private var looper: AVPlayerLooper?
        private(set) var url: URL?

        func play(_ url: URL) {
            stop()
            self.url = url
            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
            let player = AVQueuePlayer()
            player.isMuted = true
            player.allowsExternalPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            playerLayer.videoGravity = .resizeAspectFill
            playerLayer.player = player
            player.play()
        }

        func stop() {
            playerLayer.player?.pause()
            looper?.disableLooping()
            looper = nil
            playerLayer.player = nil
        }
    }
}

/// Full screen: a picture with zoom (the chat's viewer), a GIF playing (pinch, pan and double-tap
/// zoom, the same limits as a video), or the video with its controls and sound (press and hold a
/// side to go forward or back, swipe down or X to close).
/// No share sheet, no Save, no AirPlay: it stays in Hope. Opened from her post in the chat or
/// from the Found gallery.
struct FoundMediaViewer: View {
    let url: URL?
    let kind: FoundMedia.Kind?
    let onClose: () -> Void
    @State private var gif: UIImage?
    @State private var player: AVPlayer?
    /// Swipe-down-to-close progress (points pulled down); the close button fades with it.
    @State private var dismissDrag: CGFloat = 0

    init(message: ChatMessage, onClose: @escaping () -> Void) {
        self.url = ChatController.foundURL(message)
        self.kind = message.foundKind
        self.onClose = onClose
    }

    init(item: FoundItem, onClose: @escaping () -> Void) {
        self.url = item.url
        self.kind = item.kind
        self.onClose = onClose
    }

    var body: some View {
        Group {
            if let url, FileManager.default.fileExists(atPath: url.path) {
                switch kind {
                case .video:
                    ZStack {
                        if let player {
                            // Draws its own black backdrop, which fades on swipe down so the page
                            // this was opened from shows through (the cover's background is clear).
                            SeekableVideoPlayer(player: player, onClose: onClose, onDismissDrag: { dismissDrag = $0 })
                                .ignoresSafeArea()
                        } else {
                            Color.black.ignoresSafeArea()
                        }
                    }
                    .overlay(alignment: .topTrailing) { closeButton.opacity(dismissDrag > 0 ? 0 : 1) }
                    .onAppear {
                        try? AVAudioSession.sharedInstance().setCategory(.playback)
                        let p = AVPlayer(url: url)
                        p.allowsExternalPlayback = false
                        player = p
                        p.play()
                    }
                    .onDisappear {
                        player?.pause()
                        player = nil
                        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
                    }
                case .gif:
                    ZStack {
                        Color.black
                            .opacity(VideoSeek.dismissBackdropOpacity(drag: Double(dismissDrag)))
                            .ignoresSafeArea()
                        if let gif {
                            ZoomableAnimatedImage(image: gif, dismissDrag: dismissDrag, onClose: onClose) { dismissDrag = $0 }
                        }
                    }
                    .overlay(alignment: .topTrailing) { closeButton.opacity(dismissDrag > 0 ? 0 : 1) }
                    .task {
                        gif = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                            guard let data = try? Data(contentsOf: url), let frames = GIFTools.frames(data, maxSide: 1024) else { return nil }
                            let images = frames.images.map { UIImage(cgImage: $0) }
                            return images.count == 1 ? images[0] : UIImage.animatedImage(with: images, duration: frames.delays.reduce(0, +))
                        }.value
                    }
                default:
                    if let image = UIImage(contentsOfFile: url.path) {
                        ImageViewer(image: image, onKeepLook: nil, onClose: onClose)
                    } else {
                        Color.black.ignoresSafeArea().onAppear(perform: onClose)
                    }
                }
            } else {
                Color.black.ignoresSafeArea().onAppear(perform: onClose)
            }
        }
        .statusBarHidden()
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .padding(12)
                .background(.white.opacity(0.15), in: .circle)
        }
        .accessibilityLabel("Close")
        .padding()
    }
}

/// A GIF in the same full-screen viewer as a video: pinch to zoom (1x to 4x) under the fingers,
/// drag to pan while zoomed, double-tap to toggle 1x and 2x at the tap. At 1x a downward drag
/// closes it, the same distances as the video. The zoom is forgotten when this view goes away.
private struct ZoomableAnimatedImage: View {
    let image: UIImage
    var dismissDrag: CGFloat
    var onClose: () -> Void
    var onDismiss: (CGFloat) -> Void
    @State private var zoom = VideoZoom.Transform.identity
    @State private var gestureStart = VideoZoom.Transform.identity
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let viewport = VideoZoom.Size(width: Double(geo.size.width), height: Double(geo.size.height))
            AnimatedImageView(image: image)
                .allowsHitTesting(false)
                .scaleEffect(CGFloat(zoom.scale), anchor: .center)
                .offset(x: CGFloat(zoom.offset.x), y: CGFloat(zoom.offset.y) + (zoom.isZoomed ? 0 : dismissDrag))
                .frame(width: geo.size.width, height: geo.size.height)
                .background {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(magnify(viewport).simultaneously(with: drag(viewport)))
                        .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { value in
                            let point = VideoZoom.Point(x: Double(value.location.x), y: Double(value.location.y))
                            let next = VideoZoom.toggled(current: zoom, at: point, viewport: viewport)
                            withAnimation(.spring(duration: 0.3)) {
                                zoom = next
                                gestureStart = next
                            }
                        })
                }
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("GIF")
        .accessibilityHint("Pinch or double-tap to zoom")
    }

    private func magnify(_ viewport: VideoZoom.Size) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let at = VideoZoom.Point(x: Double(value.startLocation.x), y: Double(value.startLocation.y))
                zoom = VideoZoom.pinch(start: gestureStart, magnification: Double(value.magnification),
                                       startCentroid: at, centroid: at, viewport: viewport)
            }
            .onEnded { _ in
                gestureStart = zoom
                if !zoom.isZoomed {
                    withAnimation(.spring(duration: 0.25)) {
                        zoom = .identity
                        gestureStart = .identity
                    }
                }
            }
    }

    private func drag(_ viewport: VideoZoom.Size) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if !dragging {
                    dragging = true
                    gestureStart = zoom
                }
                if gestureStart.isZoomed {
                    let moved = VideoZoom.pan(
                        startOffset: gestureStart.offset,
                        translation: VideoZoom.Point(x: Double(value.translation.width), y: Double(value.translation.height)),
                        scale: gestureStart.scale, viewport: viewport
                    )
                    zoom = VideoZoom.Transform(scale: gestureStart.scale, offset: moved)
                } else if value.translation.height > abs(value.translation.width) || dismissDrag > 0 {
                    onDismiss(max(0, value.translation.height))
                }
            }
            .onEnded { value in
                dragging = false
                gestureStart = zoom
                guard !zoom.isZoomed else { return }
                if dismissDrag > 0, value.translation.height > 120 || value.predictedEndTranslation.height > 300 {
                    onClose()
                } else {
                    withAnimation(.spring(duration: 0.25)) { onDismiss(0) }
                }
            }
    }
}

/// Chat > link button (or a message that's only a link): he pastes a link to a Reddit or X post, a
/// page, or a GIF, picture or video file, confirms anyone in it is an adult, and she fetches it on
/// the phone and keeps it quietly (the Found gallery); she shows it to him later, on her own timing.
/// Nothing is fetched before he taps Send to her.
///
/// Pasting is one tap: a tap on the empty field pastes the link on the clipboard (iOS may ask
/// "Allow Paste" for that, unless Hope's Paste from Other Apps is set to Allow), and the system
/// Paste button beside Send pastes without asking. A tap on the field once it has text edits it as
/// usual, and a tap on the empty field with no link on the clipboard opens the keyboard to type one.
struct LinkGrabSheet: View {
    var herName: String
    var initialLink: String = ""
    var onSend: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var confirmAdult = false
    @State private var status: String?
    @FocusState private var fieldFocused: Bool

    private var parsed: URL? { FoundMedia.firstLink(in: link) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(fieldFocused ? "https://…" : "Tap to paste a link", text: $link, axis: .vertical)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($fieldFocused)
                        .overlay {
                            // Empty and not being typed in: a tap pastes instead of opening the keyboard.
                            if link.isEmpty && !fieldFocused {
                                Color.clear
                                    .contentShape(Rectangle())
                                    .onTapGesture(perform: tapEmptyField)
                                    .accessibilityElement()
                                    .accessibilityLabel("Link")
                                    .accessibilityValue("Empty")
                                    .accessibilityHint("Pastes the link on the clipboard, or opens the keyboard when there isn't one")
                                    .accessibilityAddTraits(.isButton)
                            }
                        }
                    HStack {
                        // The system Paste button: pastes in one tap without iOS asking first.
                        PasteButton(payloadType: String.self) { strings in
                            guard let text = strings.first else { return }
                            Task { @MainActor in apply(pasted: text, replacing: true) }
                        }
                        .labelStyle(.titleAndIcon)
                        Spacer()
                        Button("Send to \(herName)") { confirmAdult = true }
                            .bold()
                            .disabled(parsed == nil)
                    }
                    .buttonStyle(.borderless)
                    if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                } footer: {
                    Text("A Reddit or X post, a page, or a direct link to a GIF, picture or video. It's fetched on this phone only when you tap Send, kept inside Hope only (never Photos, iCloud or Files). \(herName) saves it quietly: you'll see it in the Found gallery, and she shares it with you later. You can also use Share > Hope from Safari, Reddit or X.")
                }
            }
            .navigationTitle("Share a link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .confirmationDialog("Send this to \(herName)?", isPresented: $confirmAdult, titleVisibility: .visible) {
                Button("Yes, anyone in it is an adult (18+)") {
                    guard let url = parsed else { return }
                    onSend(url)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Only media where everyone is an adult.")
            }
            .onAppear { if link.isEmpty { link = initialLink } }
        }
        .presentationDetents([.medium, .large])
    }

    /// A tap on the empty field: the link on the clipboard if there is one, otherwise the keyboard.
    /// `hasURLs` and `hasStrings` don't read the clipboard, so iOS only asks (when it asks at all)
    /// once there is something to paste.
    private func tapEmptyField() {
        let board = UIPasteboard.general
        guard board.hasURLs || board.hasStrings else {
            fieldFocused = true
            return
        }
        let text = board.url?.absoluteString ?? board.string
        if let text, FoundMedia.firstLink(in: text) != nil {
            apply(pasted: text, replacing: false)
        } else {
            status = text == nil ? nil : "There's no link on the clipboard. Type or paste one."
            fieldFocused = true
        }
    }

    /// Puts what he pasted in the field: the link alone when the text has one. With `replacing` off
    /// (a tap on the field), text already in the field is never replaced.
    private func apply(pasted text: String, replacing: Bool) {
        guard replacing || link.isEmpty else { return }
        if let url = FoundMedia.firstLink(in: text) {
            link = url.absoluteString
            status = nil
            fieldFocused = false
        } else {
            link = text
            status = "That doesn't look like an https link."
        }
    }
}

import SwiftUI
import SwiftData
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

/// What to open in the Found viewer. A value of its own, not the gallery row or the chat message,
/// so deleting that row does not dismiss the viewer before the next item can be shown.
struct FoundViewerRequest: Identifiable {
    let id = UUID()
    var startID: UUID?
    var startURL: URL?
}

/// Full screen: a picture with zoom (the chat's viewer), a GIF playing (pinch, pan and double-tap
/// zoom, the same limits as a video), or the video with its controls and sound (press and hold a
/// side to go forward or back, swipe down or X to close). While a video is on screen, Delete is the
/// trash button at the top right. It asks first. No share sheet, no Save, no AirPlay: it stays in
/// Hope. Opened from her post in the chat or from the Found gallery.
struct FoundMediaViewer: View {
    let startID: UUID?
    let startURL: URL?
    let onClose: () -> Void
    @Environment(\.modelContext) private var context
    @Query(sort: \FoundItem.savedAt, order: .reverse) private var items: [FoundItem]
    @State private var index = 0
    @State private var zoomed = false
    /// Swipe-down-to-close progress (points pulled down); the close button fades with it.
    @State private var dismissDrag: CGFloat = 0
    @State private var confirmDelete = false
    /// Set before the dialog dismisses on Delete, so that dismiss does not start playback again.
    @State private var deleting = false
    @State private var deleteTrigger = VideoDeleteTrigger()
    private var library: FoundLibrary { FoundLibrary.shared }

    init(startID: UUID? = nil, startURL: URL? = nil, onClose: @escaping () -> Void) {
        self.startID = startID
        self.startURL = startURL
        self.onClose = onClose
    }

    var body: some View {
        let pages = items.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        TabView(selection: $index) {
            ForEach(Array(pages.enumerated()), id: \.element.id) { offset, item in
                FoundStripPage(item: item, loaded: MediaStrip.resident(index, count: pages.count).contains(offset),
                               playing: offset == index, resetZoom: offset != index, onClose: onClose,
                               onZoomed: { if offset == index { zoomed = $0 } },
                               onDismissDrag: { if offset == index { dismissDrag = $0 } },
                               deleteTrigger: offset == index && item.kind == .video ? deleteTrigger : nil)
                    .tag(offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .scrollDisabled(zoomed)
        .background(Color.black.opacity(VideoSeek.dismissBackdropOpacity(drag: Double(dismissDrag))).ignoresSafeArea())
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                HStack {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(12)
                            .background(.white.opacity(0.15), in: .circle)
                    }
                    .accessibilityLabel("Close")
                    Spacer()
                    Text(MediaStrip.label(index: index, count: pages.count))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .allowsHitTesting(false)
                    Spacer()
                    if pages.indices.contains(index), pages[index].kind == .video {
                        Button {
                            deleteTrigger.pause()
                            confirmDelete = true
                        } label: {
                            Image(systemName: "trash")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(12)
                                .background(.white.opacity(0.15), in: .circle)
                        }
                        .accessibilityLabel("Delete video")
                        .accessibilityHint("Asks before removing it from Hope")
                        .opacity(dismissDrag > 0 ? 0 : 1)
                    } else {
                        Color.clear.frame(width: 44, height: 44)
                            .allowsHitTesting(false)
                    }
                }
                if library.removed != nil {
                    HStack {
                        Text("Deleted").font(.footnote)
                        Spacer()
                        Button("Undo") { library.undoDelete(context: context) }.font(.footnote.bold())
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(white: 0.16), in: .capsule)
                    .padding(.horizontal)
                }
            }
            .padding(.horizontal)
            .padding(.top, 12)
            .opacity(dismissDrag > 0 ? 0 : 1)
            .allowsHitTesting(dismissDrag == 0)
        }
        .confirmationDialog("Delete this video?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                deleting = true
                deleteTrigger.release()
                deleteCurrentVideo()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It's removed from Hope, including any time it was shown in the chat. You can undo for a few seconds.")
        }
        .onChange(of: confirmDelete) { _, showing in
            if !showing {
                if !deleting { deleteTrigger.resume() }
                deleting = false
            }
        }
        .onAppear {
            if pages.isEmpty { onClose(); return }
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            if let startID, let found = pages.firstIndex(where: { $0.id == startID }) {
                index = found
            } else if let startURL, let found = pages.firstIndex(where: { $0.url == startURL }) {
                index = found
            }
        }
        .onDisappear {
            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        }
        .onChange(of: index) { _, _ in
            zoomed = false
            dismissDrag = 0
        }
        .onChange(of: pages.map(\.id)) { _, ids in
            if ids.isEmpty {
                if library.removed == nil { onClose() }
            } else if index >= ids.count {
                index = ids.count - 1
            }
        }
        .onChange(of: library.removed?.fileName) { _, name in
            // The undo window ended, or Undo put it back. Close only once nothing is left to show.
            // Read the store again so an Undo that just saved is not missed.
            guard name == nil else { return }
            let context = context
            Task { @MainActor in
                let left = FoundLibrary.all(in: context).filter { FileManager.default.fileExists(atPath: $0.url.path) }
                if left.isEmpty { onClose() }
            }
        }
        .statusBarHidden()
    }

    /// The video on screen, through the gallery's delete (file, record, and her posts of it).
    /// The same place then shows the next item. When it was the only one, the viewer stays up
    /// long enough for Undo, then closes. The player has already let go of the file.
    private func deleteCurrentVideo() {
        let pages = items.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        guard pages.indices.contains(index), pages[index].kind == .video else { return }
        let item = pages[index]
        if let next = MediaStrip.indexAfterRemoval(of: index, count: pages.count) {
            library.delete(item, context: context)
            index = next
        } else {
            library.delete(item, context: context)
        }
    }

}

/// One file in the Found gallery. Only the page on screen and its neighbors are loaded.
private struct FoundStripPage: View {
    let item: FoundItem
    let loaded: Bool
    /// Only the page on screen plays. Neighbors stay loaded and paused.
    var playing: Bool
    var resetZoom: Bool
    var onClose: () -> Void
    var onZoomed: (Bool) -> Void
    var onDismissDrag: (CGFloat) -> Void
    var deleteTrigger: VideoDeleteTrigger?
    @State private var player: AVPlayer?
    @State private var gif: UIImage?
    @State private var still: UIImage?

    var body: some View {
        ZStack {
            Color.black
            if loaded {
                switch item.kind {
                case .video:
                    if playing, let player {
                        SeekableVideoPlayer(player: player, onClose: onClose, onDismissDrag: onDismissDrag, onZoomed: onZoomed, deleteTrigger: deleteTrigger)
                    }
                case .gif:
                    if let gif {
                        ZoomableImage(image: gif, onZoomed: onZoomed,
                                      onDismissChanged: onDismissDrag,
                                      onDismissEnded: { drag, predicted in
                                          if drag > 120 || predicted > 300 { onClose() } else { onDismissDrag(0) }
                                      },
                                      resetZoom: resetZoom)
                    } else {
                        ProgressView().tint(.white)
                    }
                case .image:
                    if let still {
                        ZoomableImage(image: still, onZoomed: onZoomed,
                                      onDismissChanged: onDismissDrag,
                                      onDismissEnded: { drag, predicted in
                                          if drag > 120 || predicted > 300 { onClose() } else { onDismissDrag(0) }
                                      },
                                      resetZoom: resetZoom)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
            }
        }
        .task(id: "\(loaded)-\(playing)") {
            if !playing {
                player?.pause()
                player = nil
            }
            guard loaded else {
                gif = nil
                still = nil
                return
            }
            switch item.kind {
            case .video:
                guard playing else { return }
                let next = AVPlayer(url: item.url)
                next.allowsExternalPlayback = false
                player = next
                next.play()
            case .gif:
                let url = item.url
                gif = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                    guard let data = try? Data(contentsOf: url) else { return nil }
                    return GIFTools.animatedImage(data)
                }.value
            case .image:
                still = UIImage(contentsOfFile: item.url.path)
            }
        }
        .onDisappear {
            player?.pause()
            player = nil
            onZoomed(false)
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

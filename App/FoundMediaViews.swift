import SwiftUI
import SwiftData
import UIKit
import ImageIO
import AVFoundation
import UniformTypeIdentifiers
import HopeCore

/// Something he shared that she posted: a picture, a GIF or a video, with her line under it.
/// The thread shows a still (a GIF's or video's first frame). It plays only when opened full screen.
/// Read from the app's own protected folder. There is no share, save or export here: it never leaves Hope.
struct FoundMediaBubble: View {
    let message: ChatMessage
    let onOpen: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18).fill(Color(white: 0.12))
                    if let url = ChatController.foundURL(message), FileManager.default.fileExists(atPath: url.path) {
                        switch message.foundKind {
                        case .gif:
                            ChatFrameStill(url: url)
                                .frame(width: 240, height: 240)
                                .overlay(alignment: .bottomLeading) { ChatGIFMark() }
                        case .video:
                            ChatFrameStill(url: url, video: true)
                                .frame(width: 240, height: 240)
                                .overlay(alignment: .bottomTrailing) {
                                    Image(systemName: "play.fill")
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
                        .background(ChatColors.incoming(colorScheme), in: .rect(cornerRadius: 18))
                        .foregroundStyle(ChatColors.foreground(outgoing: false, colorScheme))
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

/// The first frame of a chat GIF or video, at bubble size. Playback stays in the full-screen viewer.
struct ChatFrameStill: View {
    let url: URL
    var video = false
    @State private var image: UIImage?

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        return cache
    }()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color(white: 0.12)
            }
        }
        .task(id: url) {
            let key = ((video ? "v:" : "s:") + url.path) as NSString
            if let hit = Self.cache.object(forKey: key) {
                image = hit
                return
            }
            let made = await Self.frame(url, video: video)
            if let made { Self.cache.setObject(made, forKey: key) }
            image = made
        }
    }

    private static func frame(_ url: URL, video: Bool) async -> UIImage? {
        if video {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 480)
            guard let result = try? await generator.image(at: .zero) else { return nil }
            return UIImage(cgImage: result.image)
        }
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 480,
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: thumb)
        }.value
    }
}

/// The small GIF mark the Found gallery uses, so a still in the thread still reads as a GIF.
struct ChatGIFMark: View {
    var body: some View {
        Text("GIF")
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.black.opacity(0.6), in: .capsule)
            .padding(8)
            .accessibilityHidden(true)
    }
}

/// Full screen: a picture with zoom (the chat's viewer), a GIF playing (pinch, pan and double-tap
/// zoom, the same limits as a video), or the video with its controls and sound (press and hold a
/// side to go forward or back, swipe down or X to close).
/// No share sheet, no Save, no AirPlay: it stays in Hope. Opened from her post in the chat or
/// from the Found gallery. From the gallery it can play straight through (shuffled or in order):
/// each item plays once, then the next opens, and it closes after the last.
struct FoundMediaViewer: View {
    let startID: UUID?
    let startURL: URL?
    let onClose: () -> Void
    var playback: FoundPlayback = .browse
    @Query(sort: \FoundItem.savedAt, order: .reverse) private var items: [FoundItem]
    /// The play order (empty: newest first, as the gallery shows them).
    @State private var order: [UUID] = []
    @State private var index = 0
    @State private var trimming: FoundItem?
    /// Bumped after a trim so the page loads the trimmed file.
    @State private var trimCount = 0
    @State private var zoomed = false
    /// Swipe-down-to-close progress (points pulled down); the close button fades with it.
    @State private var dismissDrag: CGFloat = 0

    init(message: ChatMessage, onClose: @escaping () -> Void) {
        self.startID = nil
        self.startURL = ChatController.foundURL(message)
        self.onClose = onClose
    }

    /// `ids` is the gallery's order (newest first); playback other than browse plays them through.
    init(item: FoundItem?, ids: [UUID] = [], playback: FoundPlayback = .browse, onClose: @escaping () -> Void) {
        self.startID = item?.id
        self.startURL = item?.url
        self.onClose = onClose
        self.playback = playback
        _order = State(initialValue: playback == .browse ? [] : FoundPlayback.order(ids, start: item?.id, mode: playback))
    }

    private var pages: [FoundItem] {
        let present = items.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        guard !order.isEmpty else { return present }
        let byID = Dictionary(present.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return order.compactMap { byID[$0] }
    }

    /// Playing through: the next item, or close after the last. Not while he has zoomed in.
    private func next(after finished: Int, count: Int) {
        guard playback != .browse, finished == index, !zoomed, trimming == nil else { return }
        if index + 1 < count {
            withAnimation { index += 1 }
        } else {
            onClose()
        }
    }

    var body: some View {
        let pages = pages
        TabView(selection: $index) {
            ForEach(Array(pages.enumerated()), id: \.element.id) { offset, item in
                FoundStripPage(item: item, loaded: MediaStrip.resident(index, count: pages.count).contains(offset),
                               playing: offset == index && trimming == nil, resetZoom: offset != index, onClose: onClose,
                               onZoomed: { if offset == index { zoomed = $0 } },
                               onDismissDrag: { if offset == index { dismissDrag = $0 } },
                               autoAdvance: playback != .browse,
                               onFinished: { next(after: offset, count: pages.count) })
                    .id("\(item.id)-\(trimCount)")
                    .tag(offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .scrollDisabled(zoomed)
        .background(Color.black.opacity(VideoSeek.dismissBackdropOpacity(drag: Double(dismissDrag))).ignoresSafeArea())
        .ignoresSafeArea()
        .overlay(alignment: .top) {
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
                HStack(spacing: 6) {
                    if playback == .shuffle {
                        Image(systemName: "shuffle").accessibilityLabel("Shuffle")
                    } else if playback == .inOrder {
                        Image(systemName: "play.fill").accessibilityLabel("Playing in order")
                    }
                    Text(MediaStrip.label(index: index, count: pages.count))
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
                Spacer()
                if let item = pages[safe: index], FoundTrim.canTrim(item) {
                    Menu {
                        Button("Trim", systemImage: "scissors") { trimming = item }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.15), in: .circle)
                    }
                    .accessibilityLabel("More")
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
            }
            .padding(.horizontal)
            .padding(.top, 12)
            .opacity(dismissDrag > 0 ? 0 : 1)
        }
        .onAppear {
            if pages.isEmpty { onClose(); return }
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            if playback != .browse {
                index = 0
            } else if let startID, let found = pages.firstIndex(where: { $0.id == startID }) {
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
        .statusBarHidden()
        .fullScreenCover(item: $trimming) { item in
            FoundTrimSheet(item: item) {
                trimming = nil
                trimCount += 1
            }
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
    /// Playing through: once this page has played (a video to its end, a GIF once, a picture for a
    /// few seconds) it calls `onFinished`.
    var autoAdvance = false
    var onFinished: () -> Void = {}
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
                        SeekableVideoPlayer(player: player, onClose: onClose, onDismissDrag: onDismissDrag, onZoomed: onZoomed)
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
                if autoAdvance, let current = next.currentItem {
                    for await _ in NotificationCenter.default.notifications(named: .AVPlayerItemDidPlayToEndTime, object: current) {
                        onFinished()
                        break
                    }
                }
            case .gif:
                let url = item.url
                gif = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                    guard let data = try? Data(contentsOf: url) else { return nil }
                    return GIFTools.animatedImage(data)
                }.value
                if autoAdvance, playing, let gif {
                    try? await Task.sleep(for: .seconds(FoundPlayback.gifSeconds(duration: gif.duration)))
                    if !Task.isCancelled { onFinished() }
                }
            case .image:
                still = UIImage(contentsOfFile: item.url.path)
                if autoAdvance, playing {
                    try? await Task.sleep(for: .seconds(FoundPlayback.pictureSeconds))
                    if !Task.isCancelled { onFinished() }
                }
            }
        }
        .onDisappear {
            player?.pause()
            player = nil
            onZoomed(false)
        }
    }
}

/// Chat > link button: he pastes a link to a Reddit or X post, a page, or a GIF, picture or video
/// file, and she fetches it on the phone and keeps it quietly (the Found gallery); she shows it to
/// him later, on her own timing.
///
/// One tap (his request): Paste, or a tap on the empty field, pastes the link and saves it at once,
/// with no Send button and no pop-up. The sheet says, right beside Paste, that pasting confirms
/// everyone in it is an adult (18+); that line is his confirmation and is never removed. A typed link
/// is saved with Return. Nothing is fetched before he pastes or presses Return.
struct LinkGrabSheet: View {
    var herName: String
    var initialLink: String = ""
    var onSend: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var status: String?
    @FocusState private var fieldFocused: Bool

    private var parsed: URL? { FoundMedia.firstLink(in: link) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(fieldFocused ? "https://…" : "Tap to paste a link", text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(save)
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
                            Task { @MainActor in
                                apply(pasted: text, replacing: true)
                                save()
                            }
                        }
                        .labelStyle(.titleAndIcon)
                        Spacer()
                    }
                    .buttonStyle(.borderless)
                    Text("Pasting saves it right away and confirms everyone in it is an adult (18+).")
                        .font(.footnote.weight(.semibold))
                    if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                } footer: {
                    Text("A Reddit or X post, a page, or a direct link to a GIF, picture or video. It's fetched on this phone only when you paste it, kept inside Hope only (never Photos, iCloud or Files). \(herName) saves it quietly: you'll see it in the Found gallery, and she shares it with you later. You can also use Share > Hope from Safari, Reddit or X.")
                }
            }
            .navigationTitle("Share a link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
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
            save()
        } else {
            status = text == nil ? nil : "There's no link on the clipboard. Type or paste one."
            fieldFocused = true
        }
    }

    /// Saves the link in the field (pasting is his 18+ confirmation, as the sheet says) and closes.
    private func save() {
        guard let url = parsed else { return }
        onSend(url)
        dismiss()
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

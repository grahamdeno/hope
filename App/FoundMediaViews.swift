import SwiftUI
import SwiftData
import UIKit
import ImageIO
import AVFoundation
import Combine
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
                    RoundedRectangle(cornerRadius: 18).fill(Theme.surfaceRaised)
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
                .discreet()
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
                Theme.surfaceRaised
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
                Theme.surfaceRaised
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

/// A copy of her Found post in the chat, enough to open the viewer. The chat keeps this rather than
/// the message, so deleting the item (and with it her posts of it) leaves nothing deleted on screen.
struct FoundChatPost: Identifiable {
    let id: UUID
    let fileName: String?
    let kind: FoundMedia.Kind?
    let createdAt: Date

    init(_ message: ChatMessage) {
        id = message.id
        fileName = message.foundFileName
        kind = message.foundKind
        createdAt = message.createdAt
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
    /// The page the vertical pager rests on (kept in step with `index`).
    @State private var position: Int?
    @State private var trimming: FoundItem?
    /// The video or GIF he's putting captions on (a new captioned copy is saved; the original stays).
    @State private var captioning: FoundItem?
    @Environment(\.modelContext) private var modelContext
    /// Bumped after a trim so the page loads the trimmed file.
    @State private var trimCount = 0
    @State private var zoomed = false
    /// Swipe-down-to-close progress (points pulled down); the close button fades with it.
    @State private var dismissDrag: CGFloat = 0

    /// The chat post's own file as a page (never inserted or saved). Used only when that file isn't a
    /// Found item, such as a clip from her secret stash: the viewer then shows that one file alone
    /// instead of opening Found at its newest item.
    @State private var chatPost: FoundItem?

    /// From her post in the chat. Takes a copy of the post, not the message itself: deleting the item
    /// here also deletes her posts of it, and the chat's cover must never read a deleted message.
    init(post: FoundChatPost, onClose: @escaping () -> Void) {
        self.startID = nil
        self.startURL = post.fileName.map { Storage.imagesDirectory.appending(path: $0) }
        self.onClose = onClose
        if let name = post.fileName, let kind = post.kind {
            let item = FoundItem(kind: kind, fileName: name, sourceURL: nil, hasAudio: kind == .video, savedAt: post.createdAt)
            // Her stash clips start muted, as the videos she shows him do (the speaker button unmutes).
            item.muted = kind == .video
            _chatPost = State(initialValue: item)
        }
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
        if let loose {
            return FileManager.default.fileExists(atPath: loose.url.path) ? [loose] : []
        }
        let present = items.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        guard !order.isEmpty else { return present }
        let byID = Dictionary(present.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return order.compactMap { byID[$0] }
    }

    /// The chat post's file when it isn't in Found (her stash clips), else nil.
    private var loose: FoundItem? {
        guard let chatPost, !items.contains(where: { $0.fileName == chatPost.fileName }) else { return nil }
        return chatPost
    }

    private var library: FoundLibrary { FoundLibrary.shared }

    /// Deletes the item on screen (file and her posts of it, as the gallery's Delete does) and shows
    /// the next one. The last one closes the viewer; the gallery's Undo bar still has it.
    private func delete(_ item: FoundItem) {
        let remaining = pages.count - 1
        // Opened from her post of this item: forget the post's copy, or the viewer would show its
        // (now trashed) file alone instead of moving on through Found.
        if chatPost?.fileName == item.fileName { chatPost = nil }
        library.delete(item, context: modelContext)
        zoomed = false
        dismissDrag = 0
        if remaining <= 0 {
            onClose()
            return
        }
        if index >= remaining { index = remaining - 1 }
        // The pages under the pager just changed: snap it back onto the page now in this spot, so
        // the next item is the one on screen and the one playing (it could land between pages).
        let settle = index
        position = nil
        DispatchQueue.main.async {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { position = settle }
        }
    }

    /// Playing through: the next item, or close after the last. Not while he has zoomed in.
    private func next(after finished: Int, count: Int) {
        guard playback != .browse, finished == index, !zoomed, trimming == nil, captioning == nil else { return }
        if index + 1 < count {
            withAnimation { index += 1 }
        } else {
            onClose()
        }
    }

    var body: some View {
        let pages = pages
        // Swipe up for the next one, down for the one before (his request), one page at a time.
        // Close with the X (or press and hold a video, then pull down).
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(pages.indices, id: \.self) { offset in
                    let item = pages[offset]
                    FoundStripPage(item: item, loaded: MediaStrip.resident(index, count: pages.count).contains(offset),
                                   playing: offset == index && trimming == nil && captioning == nil, resetZoom: offset != index, onClose: onClose,
                                   onZoomed: { if offset == index { zoomed = $0 } },
                                   onDismissDrag: { if offset == index { dismissDrag = $0 } },
                                   autoAdvance: playback != .browse,
                                   onFinished: { next(after: offset, count: pages.count) })
                        .id("\(item.id)-\(trimCount)")
                        .containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position)
        .scrollIndicators(.hidden)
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
                if let item = pages[safe: index], item.kind == .video {
                    Button {
                        item.muted.toggle()
                        try? modelContext.save()
                    } label: {
                        Image(systemName: item.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.15), in: .circle)
                    }
                    .accessibilityLabel(item.muted ? "Turn sound on" : "Mute")
                }
                if loose == nil, let item = pages[safe: index], item.kind != .image {
                    // Captions on this video or GIF (his request): opens the caption controls with it.
                    Button {
                        captioning = item
                    } label: {
                        Image(systemName: "captions.bubble")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.15), in: .circle)
                    }
                    .accessibilityLabel("Add captions")
                }
                if loose == nil, let item = pages[safe: index] {
                    // One tap deletes what's on screen (his request), from the gallery or from her post in the
                    // chat; Undo below brings it back for a few seconds. Not on her stash clips (not in Found).
                    Button {
                        delete(item)
                    } label: {
                        Image(systemName: "trash")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.15), in: .circle)
                    }
                    .accessibilityLabel("Delete")
                }
                if loose == nil, let item = pages[safe: index], FoundTrim.canTrim(item) {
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
        .overlay(alignment: .bottom) {
            if library.removed != nil {
                HStack {
                    Text("Deleted").font(.footnote)
                    Spacer()
                    Button("Undo") { library.undoDelete(context: modelContext) }.font(.footnote.bold())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.surfaceToast, in: .capsule)
                .padding(.horizontal)
                .padding(.bottom, 96)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: library.removed != nil)
        .onAppear {
            if pages.isEmpty { onClose(); return }
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            if playback != .browse {
                index = 0
            } else if let startID, let found = pages.firstIndex(where: { $0.id == startID }) {
                index = found
            } else if let startURL, let found = pages.firstIndex(where: { $0.fileName == startURL.lastPathComponent }) {
                // Matched by file name: two URLs to the same file can differ (/var vs /private/var).
                index = found
            }
            position = index
        }
        .onChange(of: position) { _, new in
            if let new, new != index { index = new }
        }
        .onDisappear {
            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        }
        .onChange(of: index) { _, new in
            zoomed = false
            dismissDrag = 0
            if position != new { withAnimation { position = new } }
        }
        .statusBarHidden()
        .fullScreenCover(item: $trimming) { item in
            FoundTrimSheet(item: item) {
                trimming = nil
                trimCount += 1
            }
        }
        .fullScreenCover(item: $captioning) { item in
            FoundCaptionSheet(item: item) { saved in
                captioning = nil
                // Show the new captioned copy (newest first, so it's at the top of the gallery order).
                guard let saved, order.isEmpty else { return }
                DispatchQueue.main.async {
                    if let at = pages.firstIndex(where: { $0.id == saved }) {
                        zoomed = false
                        index = at
                        position = at
                    }
                }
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
    /// A video's first frame, shown until it is actually playing (no black wait between videos).
    @State private var poster: UIImage?
    @State private var posterHidden = false
    @State private var gif: UIImage?
    @State private var still: UIImage?

    var body: some View {
        ZStack {
            Color.black
            if loaded {
                switch item.kind {
                case .video:
                    if playing, let player {
                        SeekableVideoPlayer(player: player, onClose: onClose, onDismissDrag: onDismissDrag, onZoomed: onZoomed,
                                            swipeDownCloses: false, slideZoom: true)
                            .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { status in
                                if status == .playing { posterHidden = true }
                            }
                    }
                    if let poster, !(playing && posterHidden) {
                        Image(uiImage: poster)
                            .resizable()
                            .scaledToFit()
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                case .gif:
                    if let gif {
                        // No swipe-down close here: up and down turn the pages.
                        ZoomableImage(image: gif, onZoomed: onZoomed, resetZoom: resetZoom, slideZoom: true)
                    } else {
                        ProgressView().tint(.white)
                    }
                case .image:
                    if let still {
                        ZoomableImage(image: still, onZoomed: onZoomed, resetZoom: resetZoom, slideZoom: true)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
            }
        }
        .onChange(of: item.muted) { player?.isMuted = item.muted }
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
                if poster == nil { poster = await Self.firstFrame(of: item.url) }
                guard playing else { return }
                posterHidden = false
                let next = AVPlayer(url: item.url)
                next.allowsExternalPlayback = false
                next.isMuted = item.muted
                MediaHold.shared.track(next)
                player = next
                next.play()
                if autoAdvance, let current = next.currentItem {
                    for await _ in NotificationCenter.default.notifications(named: .AVPlayerItemDidPlayToEndTime, object: current) {
                        onFinished()
                        break
                    }
                } else if item.loops, let current = next.currentItem {
                    // A captioned copy plays over and over, like a GIF, until he moves on.
                    for await _ in NotificationCenter.default.notifications(named: .AVPlayerItemDidPlayToEndTime, object: current) {
                        await next.seek(to: .zero)
                        next.play()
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

    /// The first frame at screen size, on a background thread.
    private static func firstFrame(of url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        guard let frame = try? await generator.image(at: .zero).image else { return nil }
        return UIImage(cgImage: frame)
    }
}

/// One tap adds a link (his request): no sheet. The link on the clipboard is saved at once and
/// she fetches it on the phone and keeps it quietly in Found; she shares it later, on her own timing.
/// A view sets `pasted` to the clipboard text (or to a system PasteButton's text, which never makes
/// iOS ask "Allow Paste"); this modifier does the rest and shows a short note.
struct QuickLinkGrab: ViewModifier {
    @Binding var pasted: String?
    let herName: String
    let onLink: (URL) -> Void
    /// The link is in Found already: nothing is fetched; Found shows the one it has.
    var onAlready: ((FoundItem) -> Void)? = nil
    @Environment(\.modelContext) private var context
    @State private var note: String?

    /// The clipboard's text or link. `hasURLs`/`hasStrings` don't read it, so iOS only asks when
    /// there is something there (and never when Hope's Paste from Other Apps is set to Allow).
    @MainActor static func clipboardText() -> String {
        let board = UIPasteboard.general
        guard board.hasURLs || board.hasStrings else { return "" }
        return board.url?.absoluteString ?? board.string ?? ""
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: pasted) {
                guard let text = pasted else { return }
                pasted = nil
                guard let url = FoundMedia.firstLink(in: text) else {
                    show("There's no link on the clipboard. Copy one first.")
                    return
                }
                save(url)
            }
            .overlay(alignment: .top) {
                if let note {
                    Text(note)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: .capsule)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: note)
    }

    private func save(_ url: URL) {
        switch FoundMediaCenter.shared.known(url, context: context) {
        case .saved(let item):
            onAlready?(item)
            show("Already in Found")
            return
        case .waiting:
            show("Already saving that one")
            return
        case nil:
            break
        }
        onLink(url)
        show("Saved to Found")
    }

    private func show(_ text: String) {
        note = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            if note == text { note = nil }
        }
    }
}

extension View {
    func quickLinkGrab(pasted: Binding<String?>, herName: String, onLink: @escaping (URL) -> Void,
                       onAlready: ((FoundItem) -> Void)? = nil) -> some View {
        modifier(QuickLinkGrab(pasted: pasted, herName: herName, onLink: onLink, onAlready: onAlready))
    }
}

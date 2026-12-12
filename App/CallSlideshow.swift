import AVFoundation
import Foundation
import ImageIO
import PhotosUI
import UniformTypeIdentifiers
import SwiftData
import SwiftUI
import UIKit
import HopeCore

/// Pictures of her that he brings in himself (from his Photos, picked by hand, or Import a zip): her
/// secret stash. Each stays hidden until she sends it in a message she writes first; only then does it
/// show in the video call's "Her" source. Kept only in Application Support/Hope/Images/HerAlbum with complete file protection,
/// added only after he confirms everyone in them is an adult, never written to Photos or shared out.
enum HerAlbum {
    static var folder: URL {
        let url = Storage.imagesDirectory.appending(path: "HerAlbum", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var files: [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return items.filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Saves one picked picture (already confirmed as adults only). Returns false for data that isn't an image.
    @discardableResult
    static func add(_ data: Data) -> Bool {
        guard let kind = ImageImport.kind(data), UIImage(data: data) != nil else { return false }
        let ext: String = switch kind {
        case .png: "png"
        case .heic: "heic"
        case .webp: "webp"
        case .gif: "gif"
        case .jpeg: "jpg"
        }
        let url = folder.appending(path: "her-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(6)).\(ext)")
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            Storage.protect(url)
            return true
        } catch {
            return false
        }
    }

    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    nonisolated static func isVideoExtension(_ ext: String) -> Bool { videoExtensions.contains(ext.lowercased()) }

    /// A clip of her (Import a zip). Kept only when it really is an MP4 or QuickTime file.
    @discardableResult
    nonisolated static func addVideo(_ data: Data, ext: String) -> Bool {
        guard FoundMediaFetch.isVideoContainer(data.prefix(32)) else { return false }
        let kept = ext.lowercased() == "mov" ? "mov" : "mp4"
        let url = folder.appending(path: "her-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(6)).\(kept)")
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            Storage.protect(url)
            return true
        } catch {
            return false
        }
    }

    /// How many times she has sent each file (`HerStash.sentKey`). Counted only once it is in the chat.
    static var sentCounts: [String: Int] {
        UserDefaults.standard.dictionary(forKey: HerStash.sentKey) as? [String: Int] ?? [:]
    }

    /// Her secret stash (his request): only what she has already sent him shows in Her pictures.
    static var revealedFiles: [URL] {
        let counts = sentCounts
        return files.filter { HerStash.isRevealed($0.lastPathComponent, counts: counts) }
    }

    /// Pictures and clips still hidden in her stash, waiting to be sent.
    static var waitingCount: Int { HerStash.waitingCount(files.map(\.lastPathComponent), counts: sentCounts) }

    static func remove(_ url: URL) {
        guard url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// One picture in the slideshow.
struct CallSlide: Equatable, Identifiable {
    let url: URL
    let isVideo: Bool
    var id: String { url.lastPathComponent }
}

extension CallSlides.Source {
    /// The pictures for this source, from what's already on the phone.
    @MainActor
    func slides(in context: ModelContext) -> [CallSlide] {
        let images = Storage.imagesDirectory
        switch self {
        case .her:
            return HerAlbum.revealedFiles.map { CallSlide(url: $0, isVideo: HerAlbum.isVideoExtension($0.pathExtension)) }
        case .moments, .nsfw:
            let photos = ChatController.chatMessages(in: context).filter {
                $0.role == .assistant && $0.imageFileName != nil && !$0.imageIsAnimated && $0.foundKindRaw == nil
            }
            let picked = self == .moments ? photos : photos.filter {
                $0.hearted || CallSlides.looksIntimate([$0.imageScene, $0.imageRequest])
            }
            return picked.compactMap { $0.imageFileName }.map { CallSlide(url: images.appending(path: $0), isVideo: false) }
        case .found:
            return FoundLibrary.all(in: context).map { CallSlide(url: $0.url, isVideo: $0.kind == .video) }
        }
    }
}

/// The video call's picture: her pictures fading one into the next with a slow drift. Photos move on
/// their own; a finger on the screen holds the one showing, a flick up or down moves at his pace, and a
/// video pauses while the finger is down. With a finger down, a lock shows in the lower right: slide
/// onto it and let go to keep it paused; a tap resumes. Muted videos only, one at a time, at screen size.
struct CallSlideshow: View {
    @Environment(\.modelContext) private var context
    @AppStorage("callSlideSource") private var sourceRaw = CallSlides.Source.moments.rawValue
    /// Shows the picture now on screen to Picture in Picture (her drifting still there).
    var onPhoto: (UIImage) -> Void = { _ in }

    @State private var slides: [CallSlide] = []
    @State private var index = 0
    @State private var image: UIImage?
    @State private var shownAt = Date()
    @State private var fingerDown = false
    @State private var overLock = false
    @State private var locked = false
    @State private var player: AVPlayer?
    @State private var videoEnded: NSObjectProtocol?
    @State private var picking: [PhotosPickerItem] = []
    @State private var showPicker = false
    @State private var confirmRemove = false
    /// Import a zip into Her (the clips made from her stills).
    @State private var pickingZips = false
    @State private var importNote: String?
    @State private var heat = ModelStore.currentHeat
    /// Pictures still hidden in her stash (shown as a count only).
    @State private var waiting = HerAlbum.waitingCount

    private var source: CallSlides.Source { CallSlides.Source(rawValue: sourceRaw) ?? .moments }
    private var holding: Bool { fingerDown || locked || CallSlides.heatMode(heat) == .still }
    private var current: CallSlide? { slides.indices.contains(index) ? slides[index] : nil }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                picture(size: geo.size)
                if fingerDown || locked { lockTarget(size: geo.size) }
                if slides.isEmpty { emptyNote }
            }
            .contentShape(Rectangle())
            .gesture(touch(size: geo.size))
            .overlay(alignment: .top) { sourcePicker.padding(.top, geo.safeAreaInsets.top + 92) }
        }
        .ignoresSafeArea()
        .task(id: sourceRaw) { reload() }
        .task {
            // The clock that moves photos on, and a heat check every few seconds.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                heat = ModelStore.currentHeat
                tick()
            }
        }
        .onDisappear { stopVideo() }
        .photosPicker(isPresented: $showPicker, selection: $picking, maxSelectionCount: nil, matching: .images)
        .onChange(of: picking) { if !picking.isEmpty { importPicked() } }
        .fileImporter(isPresented: $pickingZips, allowedContentTypes: [.zip], allowsMultipleSelection: true) { picked in
            guard case .success(let urls) = picked, !urls.isEmpty else { return }
            importNote = "Importing…"
            Task { @MainActor in
                let result = await HerAlbumZipImport.run(urls) { done, total in importNote = "Importing \(done) of \(total)…" }
                importNote = "Added \(result.added) to her secret stash" + (result.failed > 0 ? " (\(result.failed) couldn't be read)." : ".")
                    + " She'll send them to you."
                waiting = HerAlbum.waitingCount
                try? await Task.sleep(for: .seconds(4))
                importNote = nil
            }
        }
        .overlay(alignment: .bottom) {
            if let importNote {
                Text(importNote).font(.footnote).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 120)
            }
        }
        .confirmationDialog("Remove this picture from Her?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { removeCurrent() }
        } message: {
            Text("It's removed from Hope only. Your Photos library isn't touched.")
        }
    }

    // MARK: Pieces

    @ViewBuilder
    private func picture(size: CGSize) -> some View {
        if let current, current.isVideo, CallSlides.heatMode(heat) == .full, let player {
            MutedVideo(player: player)
                .id(current.id)
                .transition(.opacity)
        } else if let image {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: holding)) { timeline in
                let drift = CallScript.drift(at: (holding ? shownAt : timeline.date).timeIntervalSince(shownAt) + Double(index) * 9)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(drift.scale)
                    .offset(x: drift.dx * size.width, y: drift.dy * size.height)
                    .clipped()
            }
            .id(current?.id ?? "none")
            .transition(.opacity)
        }
    }

    private func lockTarget(size: CGSize) -> some View {
        let center = CallSlides.lockCenter(width: size.width, height: size.height)
        return Image(systemName: locked ? "lock.fill" : "lock.open")
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: CallSlides.lockRadius * 2, height: CallSlides.lockRadius * 2)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().stroke(.white.opacity(overLock || locked ? 0.9 : 0.35), lineWidth: overLock ? 3 : 1.5))
            .scaleEffect(overLock ? 1.15 : 1)
            .position(x: center.x, y: center.y)
            .animation(.spring(duration: 0.25), value: overLock)
            .accessibilityLabel(locked ? "Paused. Tap to play" : "Slide here to keep it paused")
            .allowsHitTesting(false)
    }

    private var emptyNote: some View {
        VStack(spacing: 12) {
            Text(source == .her ? (waiting > 0 ? "Nothing she's sent yet." : "No pictures in Her yet.") : "Nothing here yet.")
                .font(.headline)
            if source == .her, waiting > 0 {
                Text("\(waiting) waiting in her secret stash. Each one shows here after she sends it to you.")
                    .font(.footnote).multilineTextAlignment(.center)
            }
            if source == .her {
                Button("Add pictures from Photos") { showPicker = true }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
            }
        }
        .foregroundStyle(.white)
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private var sourcePicker: some View {
        HStack(spacing: 6) {
            ForEach(CallSlides.Source.allCases, id: \.self) { item in
                Button(item.title) { sourceRaw = item.rawValue }
                    .font(.subheadline.weight(item == source ? .semibold : .regular))
                    .foregroundStyle(.white.opacity(item == source ? 1 : 0.75))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(item == source ? AnyShapeStyle(.white.opacity(0.28)) : AnyShapeStyle(.clear), in: Capsule())
            }
            if source == .her {
                Menu {
                    Button("Add pictures", systemImage: "plus") { showPicker = true }
                    Button("Import a zip", systemImage: "archivebox") { pickingZips = true }
                        .disabled(importNote != nil)
                    if current != nil {
                        Button("Remove this picture", systemImage: "trash", role: .destructive) { confirmRemove = true }
                    }
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(.white).frame(width: 32, height: 30)
                }
                .accessibilityLabel("Her pictures")
            }
        }
        .padding(4)
        .background(.ultraThinMaterial, in: Capsule())
    }

    // MARK: Touch

    private func touch(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if !fingerDown {
                    fingerDown = true
                    player?.pause()
                }
                overLock = CallSlides.isOverLock(x: value.location.x, y: value.location.y, width: size.width, height: size.height)
            }
            .onEnded { value in
                let moved = abs(value.translation.height) + abs(value.translation.width)
                defer {
                    fingerDown = false
                    overLock = false
                    if !locked { shownAt = Date(); player?.play() }
                }
                if overLock {
                    locked = true
                    return
                }
                if locked, moved < 10 {
                    // A tap while locked lets it play again.
                    locked = false
                    return
                }
                let step = CallSlides.step(translation: value.translation.height, predicted: value.predictedEndTranslation.height)
                if step != 0 { show(index + step) }
            }
    }

    // MARK: Playing

    private func reload() {
        stopVideo()
        slides = source.slides(in: context).shuffled()
        waiting = HerAlbum.waitingCount
        image = nil
        show(0)
    }

    private func tick() {
        guard !holding, let current else { return }
        if current.isVideo, CallSlides.heatMode(heat) == .full { return }   // a video moves on when it ends
        if Date().timeIntervalSince(shownAt) >= CallSlides.photoSeconds { show(index + 1) }
    }

    private func show(_ next: Int) {
        guard !slides.isEmpty else { image = nil; return }
        let target = CallSlides.wrap(next, count: slides.count)
        let slide = slides[target]
        stopVideo()
        shownAt = Date()
        if slide.isVideo {
            withAnimation(.easeInOut(duration: CallSlides.fadeSeconds)) { index = target }
            if CallSlides.heatMode(heat) == .full {
                startVideo(slide.url)
            } else {
                loadStill(slide, at: target)
            }
            return
        }
        loadStill(slide, at: target)
    }

    /// Loads a photo at screen size off the main thread (a GIF shows its first frame only; looping
    /// pictures heat the phone), then fades it in.
    private func loadStill(_ slide: CallSlide, at target: Int) {
        let url = slide.url, isVideo = slide.isVideo
        let side = max(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * UIScreen.main.scale
        Task {
            let loaded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                isVideo ? Self.videoFrame(url, side: side) : Self.downsampled(url, side: side)
            }.value
            guard slides.indices.contains(target), slides[target].url == url else { return }
            withAnimation(.easeInOut(duration: CallSlides.fadeSeconds)) {
                index = target
                image = loaded
            }
            shownAt = Date()
            if let loaded { onPhoto(loaded) }
        }
    }

    private func startVideo(_ url: URL) {
        let player = AVPlayer(url: url)
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = true
        player.currentItem?.preferredMaximumResolution = UIScreen.main.nativeBounds.size
        videoEnded = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { _ in
            Task { @MainActor in show(index + 1) }
        }
        self.player = player
        if !holding { player.play() }
    }

    private func stopVideo() {
        player?.pause()
        player = nil
        if let videoEnded { NotificationCenter.default.removeObserver(videoEnded) }
        videoEnded = nil
    }

    private func importPicked() {
        let items = picking
        picking = []
        Task {
            var added = 0
            // One at a time, so a big pick never holds every picture in memory at once.
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), HerAlbum.add(data) { added += 1 }
            }
            if added > 0 {
                waiting = HerAlbum.waitingCount
                importNote = "Added \(added) to her secret stash. She'll send them to you."
                try? await Task.sleep(for: .seconds(4))
                importNote = nil
            }
        }
    }

    private func removeCurrent() {
        guard let current, source == .her else { return }
        HerAlbum.remove(current.url)
        reload()
    }

    nonisolated private static func downsampled(_ url: URL, side: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    nonisolated private static func videoFrame(_ url: URL, side: CGFloat) -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side, height: side)
        return (try? generator.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil)).map { UIImage(cgImage: $0) }
    }
}

/// A muted video filling the screen (no controls, no AirPlay).
private struct MutedVideo: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        player.allowsExternalPlayback = false
        return view
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
}

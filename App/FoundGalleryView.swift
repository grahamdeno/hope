import SwiftUI
import SwiftData
import UIKit
import ImageIO
import AVFoundation
import HopeCore

/// Everything he has sent her: links and files he shared (Share > Hope, the link sheet) and photos he
/// sent in the chat, newest first, whether or not she has shown it to him yet. A grid with GIFs
/// playing in their cells and a still frame for each video; tap for full screen. Each cell says whether
/// she has shared it. Delete asks first and can be undone for a few seconds. There is no share, export
/// or Save to Files here: it stays in Hope. These never appear in her photo gallery.
struct FoundGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Query(sort: \FoundItem.savedAt, order: .reverse) private var items: [FoundItem]
    let herName: String
    /// Called after "Show me one now" posted something, so the chat can be shown.
    let onShared: () -> Void

    @State private var opened: FoundItem?
    @State private var pendingDelete: FoundItem?
    @State private var message: String?
    @State private var showing = false
    private var library: FoundLibrary { FoundLibrary.shared }

    private let columns = [GridItem(.adaptive(minimum: 110, maximum: 190), spacing: 2)]

    var body: some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "tray",
                                       description: Text("Links and files you share with \(herName), and photos you send her in the chat, are kept here."))
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(items) { item in
                            Button { opened = item } label: { FoundCell(item: item) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    if let source = item.sourceURL {
                                        Button("Copy link", systemImage: "link") { UIPasteboard.general.string = source }
                                    }
                                    Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = item }
                                }
                                .accessibilityLabel(label(item))
                                .accessibilityHint("Opens it full screen")
                        }
                    }
                }
            }
        }
        .navigationTitle("Found")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Show me one now") { showOne() }
                    .disabled(items.isEmpty || showing)
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .fullScreenCover(item: $opened) { item in
            FoundMediaViewer(item: item) { opened = nil }
                // Clear, so swiping a video or GIF down shows this page coming back underneath.
                .presentationBackground(.clear)
        }
        .confirmationDialog("Delete this?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let item = pendingDelete { library.delete(item, context: context) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("It's removed from Hope, including any time \(herName) showed it in the chat. You can undo for a few seconds.")
        }
        .task { FoundLibrary.migrateAll(context: context) }
        .onDisappear { library.finishRemoval() }
    }

    /// The Undo bar after a delete, or a short answer to "Show me one now".
    @ViewBuilder
    private var bottomBar: some View {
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
            .padding(.bottom, 6)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let message {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(white: 0.14), in: .capsule)
                .padding(.bottom, 6)
        }
    }

    private func showOne() {
        showing = true
        message = nil
        Task { @MainActor in
            let outcome = await library.share(chat: chat, context: context, onlyIfDue: false)
            showing = false
            switch outcome {
            case .shared: onShared()
            case .nothingSaved: message = "Nothing saved yet."
            case .notFree, .notDue: message = "\(herName) is busy. Try again in a moment."
            }
        }
    }

    private func label(_ item: FoundItem) -> String {
        let what: String
        switch item.kind {
        case .image: what = "Picture"
        case .gif: what = "GIF"
        case .video: what = "Video"
        }
        let from = item.fromHim ? "from you" : "from a link"
        return "\(what) \(from), \(item.wasShown ? "shared" : "not shared yet")"
    }
}

/// One square in the grid: the picture, the playing GIF or the video's first frame, a mark for where it
/// came from, and a badge for whether she has shared it.
private struct FoundCell: View {
    let item: FoundItem

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay { content }
            .clipped()
            .overlay(alignment: .topLeading) {
                Image(systemName: item.fromHim ? "person.fill" : "link")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(.black.opacity(0.5), in: .circle)
                    .padding(5)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottomLeading) {
                Text(item.wasShown ? "Shared" : "Not yet")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(item.wasShown ? Color.white : Color.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(item.wasShown ? Color.black.opacity(0.55) : Color.white.opacity(0.85), in: .capsule)
                    .padding(5)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var content: some View {
        if FileManager.default.fileExists(atPath: item.url.path) {
            switch item.kind {
            case .image:
                FoundGridStill(fileName: item.fileName)
            case .gif:
                FoundGridGIF(url: item.url)
            case .video:
                FoundGridVideoFrame(url: item.url)
                    .overlay {
                        Image(systemName: "play.fill")
                            .font(.callout)
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.black.opacity(0.45), in: .circle)
                            .accessibilityHidden(true)
                    }
            }
        } else {
            Image(systemName: "questionmark").foregroundStyle(.secondary)
        }
    }
}

/// A still at grid size, from the Studio's small capped thumbnail cache (never the full picture).
private struct FoundGridStill: View {
    let fileName: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.clear
            }
        }
        .task(id: fileName) { image = await StudioThumbCache.thumbnail(fileName) }
    }
}

/// A GIF playing in its cell. At most the first 40 frames at 240 px are decoded (a few MB), only while
/// the cell is on screen; they are let go when it scrolls away.
private struct FoundGridGIF: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                GridAnimatedImage(image: image)
            } else {
                Color.clear
            }
        }
        .task(id: url) {
            let url = url
            image = await Task.detached(priority: .utility) { () -> UIImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
                let count = min(CGImageSourceGetCount(source), 40)
                guard count > 0 else { return nil }
                var images: [UIImage] = []
                var total = 0.0
                for index in 0..<count {
                    guard let cg = CGImageSourceCreateThumbnailAtIndex(source, index, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: 240,
                    ] as CFDictionary) else { continue }
                    images.append(UIImage(cgImage: cg))
                    let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
                    let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                    let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
                    total += delay < 0.02 ? 0.1 : delay
                }
                guard !images.isEmpty else { return nil }
                return images.count == 1 ? images[0] : UIImage.animatedImage(with: images, duration: total)
            }.value
        }
        .onDisappear { image = nil }
    }
}

/// Fills its cell (unlike `AnimatedImageView`, which fits).
private struct GridAnimatedImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        if view.image !== image { view.image = image }
    }
}

/// A video's first frame, made once and kept in a small memory cache.
private struct FoundGridVideoFrame: View {
    let url: URL
    @State private var image: UIImage?

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 24 << 20
        return cache
    }()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.clear
            }
        }
        .task(id: url) {
            let key = url.lastPathComponent as NSString
            if let hit = Self.cache.object(forKey: key) { image = hit; return }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 360, height: 360)
            guard let result = try? await generator.image(at: .zero) else { return }
            let frame = UIImage(cgImage: result.image)
            Self.cache.setObject(frame, forKey: key, cost: Int(frame.size.width * frame.size.height * 4))
            image = frame
        }
    }
}

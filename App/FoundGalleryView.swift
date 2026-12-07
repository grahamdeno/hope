import SwiftUI
import SwiftData
import UIKit
import AVFoundation
import UniformTypeIdentifiers
import HopeCore

/// Everything he has sent her: links and files he shared (Share > Hope, the link sheet) and photos he
/// sent in the chat, newest first, whether or not she has shown it to him yet. The grid shows a still
/// for each picture, a GIF's first frame, and a video's first frame; a GIF or video plays only when
/// opened full screen. Each cell says whether she has shared it. Delete asks first and can be undone
/// for a few seconds. There is no share, export or Save to Files here: it stays in Hope. These never
/// appear in her photo gallery.
struct FoundGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Query(sort: \FoundItem.savedAt, order: .reverse) private var items: [FoundItem]
    let herName: String
    /// Called after "Show me one now" posted something, so the chat can be shown.
    let onShared: () -> Void
    /// Off on her details page, where there is nothing to dismiss.
    var showsDone = true

    @State private var opened: FoundOpen?
    @State private var trimming: FoundItem?
    /// Bumped after a trim so the grid shows the new first frame.
    @State private var trimmedAt = Date()
    /// The system Paste button's text: one tap saves the link (no sheet, no "Allow Paste").
    @State private var pastedLink: String?
    /// The item a duplicate paste points at, outlined for a moment.
    @State private var highlighted: UUID?
    /// On every time he comes in: tapping one plays the whole gallery through, shuffled.
    @State private var shuffle = true
    @State private var pendingDelete: FoundItem?
    @State private var message: String?
    @State private var showing = false
    /// The RedGIFs creators and tags whose new clips come in on their own.
    @State private var showFollowing = false
    /// Import a zip: picking zips, and the one running (count shown in the message line).
    @State private var pickingZips = false
    @State private var importingZips = false
    private var library: FoundLibrary { FoundLibrary.shared }

    @State private var filter: FoundFilter = .all

    /// The bottom bar's filter.
    enum FoundFilter: String, CaseIterable, Identifiable {
        case all = "All", photos = "Photos", videos = "Videos", gifs = "GIFs", hearted = "Hearted", followed = "Followed"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .all: "square.grid.3x3"
            case .photos: "photo"
            case .videos: "video"
            case .gifs: "square.stack.3d.forward.dottedline"
            case .hearted: "heart"
            case .followed: "person.2"
            }
        }
        func includes(_ item: FoundItem) -> Bool {
            switch self {
            case .all: true
            case .photos: item.kind == .image
            case .videos: item.kind == .video
            case .gifs: item.kind == .gif
            case .hearted: item.hearted
            case .followed: item.followLabel != nil
            }
        }
    }

    private var shown: [FoundItem] { items.filter { filter.includes($0) } }

    var body: some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "tray",
                                       description: Text("Links and files you share with \(herName), and photos you send her in the chat, are kept here."))
            } else {
                ScrollViewReader { proxy in
                ScrollView {
                    playBar
                    if shown.isEmpty {
                        ContentUnavailableView("Nothing here", systemImage: filter.symbol,
                                               description: Text("Nothing in Found matches \(filter.rawValue)."))
                            .padding(.top, 60)
                    }
                    LazyVGrid(columns: GridLayout.three, spacing: GridLayout.gap) {
                        ForEach(shown) { item in
                            Button { open(item) } label: { FoundCell(item: item).id("\(item.id)-\(trimmedAt.timeIntervalSince1970)") }
                                .buttonStyle(.plain)
                                .overlay {
                                    if highlighted == item.id {
                                        Rectangle().strokeBorder(Color.accentColor, lineWidth: 4).allowsHitTesting(false)
                                    }
                                }
                                .id(item.id)
                                .contextMenu {
                                    if let label = item.followLabel {
                                        Text("From \(label)")
                                    }
                                    Button(item.hearted ? "Remove heart" : "Heart", systemImage: item.hearted ? "heart.slash" : "heart") {
                                        item.hearted.toggle()
                                        try? context.save()
                                    }
                                    if let source = item.sourceURL {
                                        Button("Copy link", systemImage: "link") { UIPasteboard.general.string = source }
                                    }
                                    if item.kind == .video {
                                        Button(item.muted ? "Turn sound on" : "Mute", systemImage: item.muted ? "speaker.wave.2" : "speaker.slash") {
                                            item.muted.toggle()
                                            try? context.save()
                                        }
                                    }
                                    if FoundTrim.canTrim(item) {
                                        Button("Trim", systemImage: "scissors") { trimming = item }
                                    }
                                    Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = item }
                                }
                                .accessibilityLabel(label(item))
                                .accessibilityHint(shuffle ? "Plays the whole gallery full screen, shuffled, starting here" : "Opens it full screen")
                        }
                    }
                    .padding(.bottom, 70)
                }
                .modifier(GridScrollEdge())
                .onChange(of: highlighted) {
                    guard let id = highlighted else { return }
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2.5))
                        if highlighted == id { withAnimation { highlighted = nil } }
                    }
                }
                }
            }
        }
        .navigationTitle("Found")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDone {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Following", systemImage: "person.2") { showFollowing = true }
                    Button("Check followed now", systemImage: "arrow.clockwise") {
                        FollowingSync.shared.checkNow(context: context)
                        message = "Checking the creators and tags you follow…"
                    }
                    .disabled(FollowingSync.shared.running || !FollowingStore.sources.contains(where: \.isOn))
                    Divider()
                    Button("Import a zip", systemImage: "archivebox") { pickingZips = true }
                        .disabled(importingZips)
                    Button("Remove duplicates", systemImage: "square.on.square.dashed") {
                        let removed = library.removeDuplicates(context: context)
                        message = removed == 0 ? "No duplicates in Found."
                            : "Removed \(removed) duplicate\(removed == 1 ? "" : "s") from Found."
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("More")
            }
            ToolbarItem(placement: .topBarTrailing) {
                PasteButton(payloadType: String.self) { strings in
                    Task { @MainActor in pastedLink = strings.first ?? "" }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
                .accessibilityHint("Saves the link you copied to Found")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Show me one now") { showOne() }
                    .disabled(items.isEmpty || showing)
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .quickLinkGrab(pasted: $pastedLink, herName: herName, onLink: { url in
            FoundMediaCenter.shared.grab(url, context: context)
        }, onAlready: { item in highlighted = item.id })
        .fullScreenCover(item: $opened) { open in
            FoundMediaViewer(item: open.item, ids: shown.map(\.id), playback: open.playback) { opened = nil }
                // Clear, so swiping a video or GIF down shows this page coming back underneath.
                .presentationBackground(.clear)
        }
        .fullScreenCover(item: $trimming) { item in
            FoundTrimSheet(item: item) {
                trimming = nil
                trimmedAt = Date()
            }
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
        .sheet(isPresented: $showFollowing) { FollowingView() }
        .fileImporter(isPresented: $pickingZips, allowedContentTypes: [.zip], allowsMultipleSelection: true) { picked in
            guard case .success(let urls) = picked, !urls.isEmpty else { return }
            importingZips = true
            message = "Importing…"
            Task { @MainActor in
                let result = await FoundZipImport.run(urls, context: context) { done, total in
                    message = "Importing \(done) of \(total)…"
                }
                importingZips = false
                message = "Added \(result.added) to Found" + (result.failed > 0 ? " (\(result.failed) couldn't be read)." : ".")
            }
        }
        .onChange(of: FollowingSync.shared.running) { _, running in
            if !running, message?.hasPrefix("Checking the creators") == true { message = FollowingSync.shared.status }
        }
        .task { FoundLibrary.migrateAll(context: context) }
        .onDisappear { library.finishRemoval() }
    }

    /// Shuffle (on each time he comes in) and Play straight through, above the grid. Only the item
    /// on screen plays; the grid stays still frames.
    private var playBar: some View {
        HStack(spacing: 12) {
            Toggle(isOn: $shuffle) {
                Label("Shuffle", systemImage: "shuffle")
            }
            .fixedSize()
            Spacer()
            Button {
                opened = FoundOpen(item: shown.first, playback: .inOrder)
            } label: {
                Label("Play straight through", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .accessibilityHint("Plays every item full screen in the order shown, newest first")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func open(_ item: FoundItem) {
        opened = FoundOpen(item: item, playback: shuffle ? .shuffle : .browse)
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
                .onTapGesture { self.message = nil }
        } else if !items.isEmpty {
            GridCountBar(text: countText, filtered: filter != .all) {
                Picker("Show", selection: $filter) {
                    ForEach(FoundFilter.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
                }
            }
        }
    }

    /// "48 Photos, 12 Videos, 3 GIFs" for what the filter shows.
    private var countText: String {
        let list = shown
        func part(_ n: Int, _ word: String) -> String? { n == 0 ? nil : "\(n.formatted()) \(word)\(n == 1 ? "" : "s")" }
        let parts = [part(list.filter { $0.kind == .image }.count, "Photo"),
                     part(list.filter { $0.kind == .video }.count, "Video"),
                     part(list.filter { $0.kind == .gif }.count, "GIF")].compactMap { $0 }
        return parts.isEmpty ? "None" : parts.joined(separator: ", ")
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

/// One square in the grid: the picture, a GIF's first frame or the video's first frame (with its length), a mark for where
/// it came from, and a badge for whether she has shared it. A GIF is marked so the still reads as a GIF.
private struct FoundCell: View {
    let item: FoundItem
    @State private var length: String?

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay { content }
            .clipped()
            // Photos-style: quiet tiles. Only what she hasn't shown yet gets a small mark.
            .overlay(alignment: .bottomLeading) {
                if !item.wasShown {
                    Text("Not yet")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.85), in: .capsule)
                        .padding(4)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 3) {
                    if item.hearted { TileBadge(symbol: "heart.fill", tint: .pink) }
                    if item.kind == .video, item.muted { TileBadge(symbol: "speaker.slash.fill") }
                    if item.kind == .gif { TileBadge(text: "GIF") }
                    if item.kind == .video, let length { TileBadge(text: length) }
                }
                .padding(4)
            }
            .task(id: item.fileName) {
                guard item.kind == .video else { return }
                length = await FoundVideoLength.text(item.url)
            }
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var content: some View {
        if FileManager.default.fileExists(atPath: item.url.path) {
            switch item.kind {
            case .image, .gif:
                FoundGridStill(fileName: item.fileName)
            case .video:
                FoundGridVideoFrame(url: item.url)
            }
        } else {
            Image(systemName: "questionmark").foregroundStyle(.secondary)
        }
    }
}

/// A still at grid size, from the Studio's small capped thumbnail cache (never the full picture).
/// A GIF contributes its first frame only. It plays in the full-screen viewer, not in this grid.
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
            // Keyed by the file's date too, so a trimmed video shows its new first frame.
            let changed = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let key = "\(url.lastPathComponent)-\(changed)" as NSString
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

/// What the full-screen viewer opens with: the item, and whether it plays through on its own.
private struct FoundOpen: Identifiable {
    let id = UUID()
    let item: FoundItem?
    let playback: FoundPlayback
}

/// A video's length for its grid tile ("0:42"), read once per file and kept in memory.
@MainActor
enum FoundVideoLength {
    private static var cache: [String: String] = [:]

    static func text(_ url: URL) async -> String? {
        let changed = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(url.lastPathComponent)-\(changed)"
        if let hit = cache[key] { return hit }
        guard let duration = try? await AVURLAsset(url: url).load(.duration) else { return nil }
        let seconds = Int(CMTimeGetSeconds(duration).rounded())
        guard seconds > 0 else { return nil }
        let text = seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
        cache[key] = text
        return text
    }
}

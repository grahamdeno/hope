import SwiftUI
import SwiftData
import UIKit
import AVFoundation
import HopeCore

/// Everything he has sent her: links and files he shared (Share > Hope, the link sheet) and photos he
/// sent in the chat, newest first, whether or not she has shown it to him yet. The grid shows a still
/// for each picture, a GIF's first frame, and a video's first frame; a GIF or video plays only when
/// opened full screen. Each cell says whether she has shared it. Delete is at once and can be undone
/// for a few seconds (review 2, N23: no second ask). There is no share, export or Save to Files here: it stays in Hope. These never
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
    /// Review 2, N23: the Review new pager for clips pulled in from the creators and tags he follows.
    @State private var reviewing = false
    @AppStorage(FoundReview.key) private var reviewedUntil = 0.0
    @State private var message: String?
    @State private var showing = false
    /// The RedGIFs creators and tags whose new clips come in on their own.
    @State private var showFollowing = false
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
                    reviewRow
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
                                    Button("Delete", systemImage: "trash", role: .destructive) { library.delete(item, context: context) }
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
        .fullScreenCover(isPresented: $reviewing) {
            FoundReviewPager(items: FoundReview.pending(items, after: reviewedUntil)) { reviewing = false }
        }
        .sheet(isPresented: $showFollowing) { FollowingView() }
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
            // "Show me one now" lives here now instead of the top bar (review 2, N23).
            Button("Show me one") { showOne() }
                .font(.subheadline)
                .buttonStyle(.bordered)
                .disabled(items.isEmpty || showing)
                .accessibilityHint("\(herName) shows you one in the chat now")
            Button {
                opened = FoundOpen(item: shown.first, playback: .inOrder)
            } label: {
                Label("Play all", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent).tint(Theme.accent)
            .accessibilityHint("Plays every item full screen in the order shown, newest first")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// "Review 6 new clips": shown while clips from the creators and tags he follows wait for a look.
    @ViewBuilder
    private var reviewRow: some View {
        let count = FoundReview.pending(items, after: reviewedUntil).count
        if count > 0 {
            Button { reviewing = true } label: {
                HStack {
                    Label("Review \(count) new clip\(count == 1 ? "" : "s")", systemImage: "rectangle.stack")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("Keep, heart or delete").font(.caption).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.top, 8)
        }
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
            .background(Theme.surfaceToast, in: .capsule)
            .padding(.horizontal)
            .padding(.bottom, 6)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let message {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Theme.surfaceToast, in: .capsule)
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
        Theme.surfaceRaised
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
                    if item.hearted { TileBadge(symbol: "heart.fill", tint: Theme.heart) }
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


/// Review 2, N23: which followed clips are new. A clip counts as reviewed once he has kept, hearted or
/// deleted it in the pager (or any clip saved before it), so the mark is one date in UserDefaults.
enum FoundReview {
    static let key = "foundReviewedUntil"

    /// Followed clips saved after the mark, oldest first (the order they came in).
    static func pending(_ items: [FoundItem], after mark: Double) -> [FoundItem] {
        items.filter { $0.followLabel != nil && $0.savedAt.timeIntervalSince1970 > mark }
            .sorted { $0.savedAt < $1.savedAt }
    }

    static func markReviewed(_ item: FoundItem) {
        let stamp = item.savedAt.timeIntervalSince1970
        if stamp > UserDefaults.standard.double(forKey: key) { UserDefaults.standard.set(stamp, forKey: key) }
    }
}

/// One new clip at a time with Delete, Heart and Keep; each moves straight to the next (Darkroom-style
/// triage). Play opens it full screen. Nothing is screened; these are only his choices.
private struct FoundReviewPager: View {
    @Environment(\.modelContext) private var context
    /// Taken once when the pager opens, so the list doesn't shift under him as clips are deleted.
    @State private var items: [FoundItem]
    let onClose: () -> Void
    @State private var index = 0

    init(items: [FoundItem], onClose: @escaping () -> Void) {
        _items = State(initialValue: items)
        self.onClose = onClose
    }
    @State private var playing: FoundOpen?
    private var library: FoundLibrary { FoundLibrary.shared }

    private var current: FoundItem? { items.indices.contains(index) ? items[index] : nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let item = current {
                    Text("\(index + 1) of \(items.count)\(item.followLabel.map { " · from \($0)" } ?? "")")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button { playing = FoundOpen(item: item, playback: .browse) } label: {
                        FoundCell(item: item)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
                            .overlay {
                                if item.kind != .image {
                                    Image(systemName: "play.circle.fill").font(.system(size: 56)).foregroundStyle(.white.opacity(0.85))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.kind == .image ? "Photo. Opens it full screen." : "Plays it full screen")
                    .padding(.horizontal)
                    Spacer(minLength: 0)
                    HStack(spacing: 12) {
                        action("Delete", "trash", tint: .red) { library.delete(item, context: context) }
                        action(item.hearted ? "Hearted" : "Heart", item.hearted ? "heart.fill" : "heart", tint: Theme.heart) {
                            item.hearted = true
                            try? context.save()
                        }
                        action("Keep", "checkmark", tint: Theme.accentTint) {}
                    }
                    .padding(.horizontal)
                    if library.removed != nil {
                        // Puts the last one back in Found; the pager carries on from here.
                        Button("Undo delete") { library.undoDelete(context: context) }
                        .font(.footnote.bold())
                    }
                } else {
                    ContentUnavailableView("All caught up", systemImage: "checkmark.circle",
                                           description: Text("New clips from the creators and tags you follow show up here."))
                }
            }
            .padding(.vertical)
            .navigationTitle("Review new")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: onClose) } }
            .fullScreenCover(item: $playing) { open in
                FoundMediaViewer(item: open.item, ids: open.item.map { [$0.id] } ?? [], playback: open.playback) { playing = nil }
            }
            .onDisappear { library.finishRemoval() }
        }
    }

    /// One big button; it does its job, marks the clip reviewed and moves on.
    private func action(_ title: String, _ symbol: String, tint: Color, _ run: @escaping () -> Void) -> some View {
        Button {
            guard let item = current else { return }
            FoundReview.markReviewed(item)
            run()
            withAnimation { index += 1 }
        } label: {
            Label(title, systemImage: symbol)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.bordered)
        .tint(tint)
    }
}

import SwiftUI
import SwiftData
import UIKit
import ImageIO
import HopeCore

/// Every photo she has sent in the chat, newest first, in a grid. Cells load small ImageIO
/// thumbnails only when they scroll into view (StudioThumbCache: never the full picture, and a
/// capped cache), so a long history doesn't decode hundreds of full-size photos at once.
/// Delete asks first, then removes that photo and its chat message together; Undo puts them back
/// for a few seconds.
struct ChatGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    private let galleryCaptionPick = FeatureFlags.galleryCaptionPickOn
    @Query private var photos: [ChatMessage]
    @Query(sort: \CaptionedPhoto.createdAt, order: .reverse) private var studio: [CaptionedPhoto]
    /// Closes the gallery and scrolls the chat to that message.
    let onJump: (UUID) -> Void
    /// Off on her details page, where there is nothing to dismiss.
    let showsDone: Bool
    /// The open pager. It carries the ids it swipes through (the ones the filter showed, in grid order),
    /// so the full-screen cover never reads a separate list that may not have reached it yet.
    @State private var opened: GalleryStart?
    @State private var viewingStudio: CaptionViewerStart?
    @State private var pendingDelete: ChatMessage?
    @State private var pendingStudioDelete: CaptionedPhoto?
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var captioning: CaptionSession?
    @State private var confirmDeleteMany = false
    @State private var filter: PhotoFilter = .all
    /// "Make it move": the GIF maker with that photo picked (her chat photos are copied into Studio first).
    @State private var moving: CaptionedPhoto?
    @State private var newestFirst = true

    /// The bottom bar's filter: everything, hearted ones, her chat photos, Studio (captioned photos and GIFs), GIFs.
    enum PhotoFilter: String, CaseIterable, Identifiable {
        case all = "All", hearted = "Hearted", chat = "Chat photos", studio = "Studio", gifs = "GIFs"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .all: "square.grid.3x3"
            case .hearted: "heart"
            case .chat: "bubble.left"
            case .studio: "paintpalette"
            case .gifs: "square.stack.3d.forward.dottedline"
            }
        }
    }

    /// One square: her chat photo or a Studio piece.
    struct Tile: Identifiable {
        let id: UUID
        let date: Date
        let fileName: String
        let animated: Bool
        let hearted: Bool
        var message: ChatMessage?
        var studio: CaptionedPhoto?
    }

    init(showsDone: Bool = true, onJump: @escaping (UUID) -> Void) {
        self.onJump = onJump
        self.showsDone = showsDone
        let hers = ChatRole.assistant.rawValue
        _photos = Query(filter: #Predicate<ChatMessage> { $0.isSetup == false && $0.roleRaw == hers && $0.imageFileName != nil },
                        sort: \ChatMessage.createdAt, order: .reverse)
    }

    private var tiles: [Tile] {
        var list: [Tile] = []
        if filter != .studio {
            list += photos.compactMap { m in
                m.imageFileName.map { Tile(id: m.id, date: m.createdAt, fileName: $0, animated: m.imageIsAnimated, hearted: m.hearted, message: m) }
            }
        }
        if filter != .chat {
            list += studio.compactMap { p in
                p.fileName.map { Tile(id: p.id, date: p.createdAt, fileName: $0, animated: p.isAnimated, hearted: p.hearted, studio: p) }
            }
        }
        switch filter {
        case .hearted: list = list.filter(\.hearted)
        case .gifs: list = list.filter(\.animated)
        case .all, .chat, .studio: break
        }
        return list.sorted { newestFirst ? $0.date > $1.date : $0.date < $1.date }
    }

    var body: some View {
        let shown = tiles
        Group {
            if photos.isEmpty && studio.isEmpty {
                ContentUnavailableView("No photos yet", systemImage: "photo.on.rectangle",
                                       description: Text("Photos she sends you show up here."))
            } else if shown.isEmpty {
                ContentUnavailableView("Nothing here", systemImage: filter.symbol,
                                       description: Text("No photos match \(filter.rawValue)."))
            } else {
                ScrollView {
                    LazyVGrid(columns: GridLayout.three, spacing: GridLayout.gap) {
                        ForEach(shown) { tile in
                            cell(tile, in: shown)
                        }
                    }
                    .padding(.bottom, 70)
                }
                .modifier(GridScrollEdge())
            }
        }
        .navigationTitle("Her photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDone {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            if !shown.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button(selecting ? "Cancel" : "Select") {
                        selecting.toggle()
                        if !selecting { selected = [] }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                // Select picks any of them: Delete removes them (after asking); Send to Captions (when that
                // setting is on) copies her still chat photos.
                let pickedChat = photos.filter { selected.contains($0.id) }
                GallerySelectionBar(
                    count: selected.count,
                    total: shown.count,
                    actionTitle: galleryCaptionPick && pickedChat.contains(where: canCaption) ? "Send to Captions" : nil,
                    actionHint: "Copies the still photos you picked into Captioned photos and opens the caption editor",
                    onToggleAll: {
                        if selected.count == shown.count { selected = [] } else { selected = Set(shown.map(\.id)) }
                    },
                    onAction: { sendToCaptions(pickedChat) },
                    onDelete: { confirmDeleteMany = true }
                )
            } else if chat.undoable != nil {
                MessageDeletedBar { withAnimation { chat.undoDelete(context: context) } }
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if !(photos.isEmpty && studio.isEmpty) {
                GridCountBar(text: countText(shown), filtered: filter != .all) {
                    Picker("Show", selection: $filter) {
                        ForEach(PhotoFilter.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
                    }
                    Picker("Order", selection: $newestFirst) {
                        Label("Newest first", systemImage: "arrow.down").tag(true)
                        Label("Oldest first", systemImage: "arrow.up").tag(false)
                    }
                }
            }
        }
        .confirmationDialog(selected.count == 1 ? GalleryDelete.title : "Delete \(selected.count) photos?",
                            isPresented: $confirmDeleteMany, titleVisibility: .visible) {
            Button(selected.count == 1 ? "Delete" : "Delete \(selected.count) photos", role: .destructive) {
                chat.deleteMany(photos.filter { selected.contains($0.id) }, context: context)
                for piece in studio where selected.contains(piece.id) { CaptionedPhotoFiles.delete(piece, context: context) }
                selected = []
                selecting = false
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Chat photos are removed from the chat too, with their captions. This can't be undone.")
        }
        .sheet(item: $captioning) { session in
            NavigationStack {
                CaptionQueueView(photos: session.photos) { captioning = nil }
            }
        }
        .navigationDestination(item: $moving) { photo in
            GIFMakerView(startWith: photo.id) { made in
                moving = nil
                viewingStudio = CaptionViewerStart(id: made.id)
            }
        }
        .fullScreenCover(item: $viewingStudio) { start in
            CaptionPhotoPager(startID: start.id, allowsEditing: true, shelf: .all) { viewingStudio = nil }
        }
        .fullScreenCover(item: $opened) { start in
            GalleryPager(items: pagerItems(start),
                         index: start.index,
                         onJump: { id in
                             opened = nil
                             onJump(id)
                         },
                         onHeart: { id in
                             if let message = photos.first(where: { $0.id == id }) { chat.toggleHeart(message, context: context) }
                         },
                         onDelete: { id in
                             if let message = photos.first(where: { $0.id == id }) { chat.delete(message, context: context) }
                         },
                         onUndo: { withAnimation { chat.undoDelete(context: context) } },
                         showsUndo: chat.undoable != nil,
                         onClose: { opened = nil })
        }
        .confirmationDialog(GalleryDelete.title, isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let message = pendingDelete { chat.delete(message, context: context) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(GalleryDelete.note)
        }
        .confirmationDialog("Delete this from Studio?", isPresented: Binding(
            get: { pendingStudioDelete != nil }, set: { if !$0 { pendingStudioDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let piece = pendingStudioDelete { CaptionedPhotoFiles.delete(piece, context: context) }
                pendingStudioDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingStudioDelete = nil }
        }
        #if DEBUG
        .task {
            if UITestHarness.opensPager, !photos.isEmpty {
                try? await Task.sleep(for: .seconds(2))
                opened = GalleryStart(index: 0, ids: photos.map(\.id))
                // Swipe through a stretch of photos the way his thumb would.
                for step in 1..<min(photos.count, 12) {
                    try? await Task.sleep(for: .milliseconds(600))
                    NotificationCenter.default.post(name: GalleryPager.debugAdvance, object: step)
                }
            }
        }
        #endif
    }

    /// The pager's photos, looked up live by id: a deleted one drops out and Undo puts it back.
    private func pagerItems(_ start: GalleryStart) -> [GalleryItem] {
        let byID = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return start.ids.compactMap { id in
            guard let m = byID[id], let fileName = m.imageFileName else { return nil }
            return GalleryItem(id: m.id, fileName: fileName, date: m.createdAt, hearted: m.hearted,
                               animated: m.imageIsAnimated, canKeepLook: m.imageSeed != nil)
        }
    }

    private func countText(_ shown: [Tile]) -> String {
        let gifs = shown.filter(\.animated).count
        let stills = shown.count - gifs
        if gifs == 0 { return "\(stills.formatted()) Photo\(stills == 1 ? "" : "s")" }
        if stills == 0 { return "\(gifs.formatted()) GIF\(gifs == 1 ? "" : "s")" }
        return "\(stills.formatted()) Photo\(stills == 1 ? "" : "s"), \(gifs.formatted()) GIF\(gifs == 1 ? "" : "s")"
    }

    @ViewBuilder
    private func cell(_ tile: Tile, in shown: [Tile]) -> some View {
        Button {
            if selecting {
                if selected.contains(tile.id) { selected.remove(tile.id) } else { selected.insert(tile.id) }
            } else if let message = tile.message {
                let list = shown.compactMap(\.message)
                opened = GalleryStart(index: list.firstIndex { $0.id == message.id } ?? 0, ids: list.map(\.id))
            } else if let piece = tile.studio {
                viewingStudio = CaptionViewerStart(id: piece.id)
            }
        } label: {
            GalleryCell(fileName: tile.fileName, animated: tile.animated, hearted: tile.hearted,
                        studio: tile.studio != nil, choosing: selecting, picked: selecting && selected.contains(tile.id))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selecting && selected.contains(tile.id) ? .isSelected : [])
        .accessibilityLabel((tile.studio != nil ? "Studio piece from " : "Photo from ") + tile.date.formatted(date: .abbreviated, time: .shortened))
        .contextMenu {
            if let message = tile.message {
                Button(message.hearted ? "Remove heart" : "Heart", systemImage: message.hearted ? "heart.slash" : "heart") {
                    chat.toggleHeart(message, context: context)
                }
                if canCaption(message) {
                    Button("Make it move", systemImage: "wand.and.sparkles") { makeItMove(message) }
                }
                if galleryCaptionPick, canCaption(message) {
                    Button("Send to Captions", systemImage: "text.below.photo") { sendToCaptions([message]) }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = message }
            } else if let piece = tile.studio {
                Button(piece.hearted ? "Remove heart" : "Heart", systemImage: piece.hearted ? "heart.slash" : "heart") {
                    piece.hearted.toggle()
                    try? context.save()
                }
                if !piece.isAnimated {
                    Button("Make it move", systemImage: "wand.and.sparkles") { moving = piece }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { pendingStudioDelete = piece }
            }
        }
    }

    /// A copy of her chat photo goes into Studio (the GIF maker works on Studio photos), then the maker opens.
    private func makeItMove(_ message: ChatMessage) {
        guard let url = ChatController.imageURL(message),
              let copy = ChatController.sendToCaptions(url, request: message.imageRequest ?? "", recipeData: message.recipeData, context: context)
        else { return }
        moving = copy
    }

    private func canCaption(_ message: ChatMessage) -> Bool {
        message.imageFileName != nil && !message.imageIsAnimated
    }

    /// The chat's Send to Captions: a separate copy in Captioned photos, then the same editor.
    private func sendToCaptions(_ messages: [ChatMessage]) {
        var made: [CaptionedPhoto] = []
        for message in messages where canCaption(message) {
            guard let url = ChatController.imageURL(message),
                  let photo = ChatController.sendToCaptions(
                    url, request: message.imageRequest ?? "", recipeData: message.recipeData, context: context
                  ) else { continue }
            made.append(photo)
        }
        selected = []
        selecting = false
        if !made.isEmpty { captioning = CaptionSession(photos: made) }
    }
}

struct GalleryStart: Identifiable {
    let index: Int
    /// The photos it swipes through, in order.
    var ids: [UUID] = []
    let id = UUID()
}

struct GalleryItem: Identifiable, Equatable {
    let id: UUID
    let fileName: String
    let date: Date
    var hearted: Bool = false
    var animated: Bool = false
    /// Her photo has a saved seed, so "Keep this look" applies.
    var canKeepLook: Bool = false
}

private struct GalleryCell: View {
    let fileName: String
    let animated: Bool
    var hearted: Bool = false
    var studio: Bool = false
    var choosing: Bool = false
    var picked: Bool = false
    @State private var image: UIImage?

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if hearted {
                    TileBadge(symbol: "heart.fill", tint: .pink).padding(4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 3) {
                    if studio { TileBadge(symbol: "paintpalette.fill") }
                    if animated { TileBadge(text: "GIF") }
                }
                .padding(4)
            }
            .overlay(alignment: .topTrailing) {
                if choosing { TilePickMark(picked: picked) }
            }
            .overlay {
                if picked { Color.white.opacity(0.18).allowsHitTesting(false) }
            }
            .contentShape(Rectangle())
            // Loaded when the cell appears, dropped when it scrolls away (the cache keeps recent ones).
            .task(id: fileName) { image = await StudioThumbCache.thumbnail(fileName) }
            .onDisappear { image = nil }
    }
}

/// Full screen, swipe between her photos. Each page decodes its photo at screen size when it
/// shows and lets go of it when it leaves, so only a few are ever in memory. A sideways swipe
/// turns the page; while zoomed that drag pans instead. Delete (in More) asks first.
struct GalleryPager: View {
    let items: [GalleryItem]
    @State var index: Int
    let onJump: (UUID) -> Void
    var onHeart: ((UUID) -> Void)? = nil
    var onKeepLook: ((UUID) -> Void)? = nil
    /// Confirmed delete. Nil hides Delete, so his own photos opened from the chat stay as they were.
    var onDelete: ((UUID) -> Void)? = nil
    var onUndo: (() -> Void)? = nil
    var showsUndo: Bool = false
    let onClose: () -> Void
    @State private var sharing: URL?
    @State private var saving: URL?
    @State private var hearted: Set<UUID> = []
    @State private var zoomed = false
    @State private var dismissDrag: CGFloat = 0
    @State private var confirmDelete = false
    /// The photo just deleted from this pager, so Undo can put it back on screen.
    @State private var restoring: UUID?

    #if DEBUG
    static let debugAdvance = Notification.Name("GalleryPager.debugAdvance")
    #endif

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                GalleryPage(fileName: item.fileName, animated: item.animated,
                            loaded: MediaStrip.resident(index, count: items.count).contains(offset),
                            resetZoom: offset != index,
                            onZoomed: { if offset == index { zoomed = $0 } },
                            onDismissChanged: { if offset == index { dismissDrag = $0 } },
                            onDismissEnded: { drag, predicted in
                                if drag > 120 || predicted > 300 { onClose() }
                                else { withAnimation(.spring(duration: 0.25)) { dismissDrag = 0 } }
                            })
                    .tag(offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .scrollDisabled(zoomed)
        .background(Color.black.opacity(VideoSeek.dismissBackdropOpacity(drag: Double(dismissDrag))).ignoresSafeArea())
        .offset(y: dismissDrag)
        .onAppear {
            hearted = Set(items.filter(\.hearted).map(\.id))
            if items.isEmpty { onClose() }
        }
        .onChange(of: index) { _, _ in zoomed = false; dismissDrag = 0 }
        .onChange(of: items.map(\.id)) { previous, next in
            hearted = Set(items.filter(\.hearted).map(\.id))
            let showingID = previous.indices.contains(index) ? previous[index] : nil
            guard let landed = MediaStrip.indexAfterRemoval(previous: previous, showing: index, next: next, prefer: restoring) else {
                onClose()
                return
            }
            if let restoring, !previous.contains(restoring), next.contains(restoring) { self.restoring = nil }
            // The next photo can slide into the same index. The zoom lock belongs to the photo
            // that left, so drop it even when the index number does not change.
            let pageChanged = !next.indices.contains(landed) || next[landed] != showingID
            if landed != index { index = landed }
            if pageChanged {
                zoomed = false
                dismissDrag = 0
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            HStack {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.title3.bold()).padding(12).background(.black.opacity(0.5), in: .circle)
                }
                .accessibilityLabel("Close")
                Spacer()
                if items.indices.contains(index) {
                    Text(MediaStrip.label(index: index, count: items.count)).font(.footnote).foregroundStyle(.white.opacity(0.8))
                }
                if let item = current, item.canKeepLook, let onKeepLook {
                    Button { onKeepLook(item.id) } label: {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                            .font(.title3.bold()).padding(12).background(.black.opacity(0.5), in: .circle)
                    }
                    .accessibilityLabel("Keep this look")
                }
                if let item = current, onHeart != nil {
                    Button {
                        if hearted.contains(item.id) { hearted.remove(item.id) } else { hearted.insert(item.id) }
                        onHeart?(item.id)
                    } label: {
                        Image(systemName: hearted.contains(item.id) ? "heart.fill" : "heart")
                            .font(.title3.bold()).padding(12).background(.black.opacity(0.5), in: .circle)
                            .foregroundStyle(hearted.contains(item.id) ? .pink : .white)
                    }
                    .accessibilityLabel(hearted.contains(item.id) ? "Remove heart" : "Heart")
                }
                Spacer()
                Menu {
                    if let item = current {
                        Button("Show in chat", systemImage: "text.bubble") { onJump(item.id) }
                        Button("Share…", systemImage: "square.and.arrow.up") { sharing = url(item) }
                        Button("Save to Files…", systemImage: "folder") { saving = url(item) }
                        if onDelete != nil {
                            Divider()
                            Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.title3.bold()).padding(12).background(.black.opacity(0.5), in: .circle)
                }
                .accessibilityLabel("More")
            }
            .foregroundStyle(.white)
            .padding(.horizontal)
            .padding(.top, 50)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 12) {
                if showsUndo, let onUndo {
                    MessageDeletedBar(onUndo: onUndo)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let item = current {
                    Button { onJump(item.id) } label: {
                        Label(item.date.formatted(date: .abbreviated, time: .shortened), systemImage: "text.bubble")
                            .font(.footnote.bold())
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.black.opacity(0.55), in: .capsule)
                    }
                    .foregroundStyle(.white)
                    .accessibilityLabel("Show in chat")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 40)
        }
        .sheet(item: Binding(get: { sharing.map(SheetURL.init) }, set: { sharing = $0?.url })) { sheet in
            ShareSheet(url: sheet.url)
        }
        .sheet(item: Binding(get: { saving.map(SheetURL.init) }, set: { saving = $0?.url })) { sheet in
            SaveToFiles(url: sheet.url)
        }
        .confirmationDialog(GalleryDelete.title, isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let item = current else { return }
                restoring = item.id
                onDelete?(item.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(GalleryDelete.note)
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Self.debugAdvance)) { note in
            if let step = note.object as? Int, items.indices.contains(step) {
                index = step
                UITestHarness.note("pager on photo \(step + 1) of \(items.count)")
            }
        }
        #endif
    }

    private var current: GalleryItem? { items.indices.contains(index) ? items[index] : nil }
    private func url(_ item: GalleryItem) -> URL { Storage.imagesDirectory.appending(path: item.fileName) }
}

private struct SheetURL: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct GalleryPage: View {
    let fileName: String
    var animated: Bool = false
    var loaded: Bool = true
    var resetZoom: Bool = false
    var onZoomed: (Bool) -> Void = { _ in }
    var onDismissChanged: (CGFloat) -> Void = { _ in }
    var onDismissEnded: (CGFloat, CGFloat) -> Void = { _, _ in }
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.black
            if let image, loaded {
                ZoomableImage(image: image, onZoomed: onZoomed, onDismissChanged: onDismissChanged,
                              onDismissEnded: onDismissEnded, resetZoom: resetZoom)
            } else if loaded {
                ProgressView().tint(.white)
            }
        }
        .task(id: "\(fileName)-\(loaded)") {
            guard loaded else { image = nil; return }
            let url = Storage.imagesDirectory.appending(path: fileName)
            if animated {
                image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                    guard let data = try? Data(contentsOf: url) else { return nil }
                    return GIFTools.animatedImage(data)
                }.value
            } else {
                let side = Int(max(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * UIScreen.main.scale)
                image = await Task.detached(priority: .userInitiated) { GalleryPage.decode(url, maxPixels: side) }.value
            }
        }
        .onDisappear { image = nil }
    }

    /// A still photo at screen size. GIFs are loaded as an animation instead.
    nonisolated static func decode(_ url: URL, maxPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// The system share sheet for one photo, only when he taps Share. "Save to Photos" is left out:
/// Hope never writes to the photo library.
private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.excludedActivityTypes = [.saveToCameraRoll, .assignToContact, .addToReadingList]
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Files' own export sheet: a copy goes where he picks.
private struct SaveToFiles: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

/// The question both the grid and the full-screen photo ask before a delete.
private enum GalleryDelete {
    static let title = "Delete this photo?"
    static let note = "It's removed from Her photos and from the chat. The caption goes with it. You can undo for a few seconds."
}

/// The same short undo the chat shows after a message is deleted. The gallery and the pager each
/// draw one, because each covers the bar underneath it.
private struct MessageDeletedBar: View {
    let onUndo: () -> Void

    var body: some View {
        HStack {
            Text("Message deleted").font(.footnote)
            Spacer()
            Button("Undo", action: onUndo).font(.footnote.bold())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(white: 0.16), in: .capsule)
        .padding(.horizontal)
    }
}

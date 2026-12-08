import SwiftUI
import SwiftData
import UIKit
import ImageIO
import PhotosUI
import UniformTypeIdentifiers
import HopeCore

/// The gallery of captioned photos: ones made here, and his own photos brought in from Photos,
/// Files, a zip or the clipboard (kept inside Hope only, never saved back to Photos).
struct CaptionedPhotosView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    private let zipPhotoImport = FeatureFlags.zipPhotoImportOn
    private let galleryCaptionPick = FeatureFlags.galleryCaptionPickOn
    @State private var makingGIF = false
    @State private var linkingGIF = false
    @Query(sort: \CaptionedPhoto.createdAt, order: .reverse) private var photos: [CaptionedPhoto]
    /// Which shelf this gallery shows: captioned stills, GIFs, or both.
    var shelf: CaptionShelf = .all
    private var shown: [CaptionedPhoto] { photos.filter { shelf.includes($0) } }
    @State private var editing: CaptionedPhoto?
    @State private var creating = false
    @State private var picking = false
    @State private var items: [PhotosPickerItem] = []
    @State private var importingFiles = false
    @State private var importingZip = false
    @State private var pending: [Data] = []
    @State private var pendingGIF: Data?
    @State private var pendingZip: Data?
    @State private var pendingZipItems: [ZipPhotoImport.Item] = []
    @State private var pendingZipTruncated = 0
    @State private var addingZip = false
    @State private var status: String?
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var captioning: CaptionSession?
    /// Photos waiting for the delete confirmation (one from long-press, or the picked ones).
    @State private var pendingDelete: Set<UUID> = []
    /// The full-screen viewer, opened on this photo.
    @State private var viewing: CaptionViewerStart?
    /// "Make it move" on a still: the GIF maker with that photo picked.
    @State private var moving: CaptionedPhoto?
    @State private var heartedOnly = false
    private var listed: [CaptionedPhoto] { heartedOnly ? shown.filter(\.hearted) : shown }

    var body: some View {
        ScrollView {
            if let status {
                Text(status).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            }
            if shown.isEmpty {
                if shelf == .gifs {
                    ContentUnavailableView("No GIFs yet", systemImage: "square.stack.3d.forward.dottedline",
                                           description: Text("Make one from her photos or from a link with +."))
                        .padding(.top, 80)
                } else {
                    ContentUnavailableView("No captioned photos yet", systemImage: "text.below.photo",
                                           description: Text("Describe a photo of her and the words to put on it, or bring in one of yours with +."))
                        .padding(.top, 80)
                }
            }
            LazyVGrid(columns: GridLayout.three, spacing: GridLayout.gap) {
                ForEach(listed) { photo in
                    Button {
                        if selecting {
                            if selected.contains(photo.id) { selected.remove(photo.id) } else { selected.insert(photo.id) }
                        } else if (photo.fileName ?? photo.plainFileName) != nil {
                            // Photo first: full screen, swipe through all of them; Edit is a sheet there.
                            viewing = CaptionViewerStart(id: photo.id)
                        } else {
                            editing = photo
                        }
                    } label: {
                        StudioThumb(fileName: photo.fileName ?? photo.plainFileName, square: true)
                            .overlay(alignment: .bottomTrailing) {
                                if photo.isAnimated { TileBadge(text: "GIF").padding(4) }
                            }
                            .overlay(alignment: .bottomLeading) {
                                if photo.hearted { TileBadge(symbol: "heart.fill", tint: .pink).padding(4) }
                            }
                            .overlay(alignment: .topTrailing) {
                                if selecting { TilePickMark(picked: selected.contains(photo.id)) }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selecting && selected.contains(photo.id) ? .isSelected : [])
                    .contextMenu {
                        Button(photo.hearted ? "Remove heart" : "Heart", systemImage: photo.hearted ? "heart.slash" : "heart") {
                            chat.toggleHeart(photo, context: context, modelStore: modelStore)
                        }
                        if photo.isAnimated {
                            Button(photo.caption.isEmpty ? "Add words" : "Edit words", systemImage: "textformat") { editing = photo }
                        } else {
                            Button("Edit", systemImage: "slider.horizontal.3") { editing = photo }
                            Button("Make it move", systemImage: "wand.and.sparkles") { moving = photo }
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = [photo.id] }
                    }
                }
            }
            .padding(.bottom, 70)
        }
        .modifier(GridScrollEdge())
        .navigationDestination(item: $moving) { photo in
            GIFMakerView(startWith: photo.id) { made in moving = nil; open(made) }
        }
        .navigationTitle(shelf.title)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !shown.isEmpty {
                    Button(selecting ? "Cancel" : "Select") {
                        selecting.toggle()
                        if !selecting { selected = [] }
                    }
                    .disabled(addingZip)
                }
                if !selecting {
                    Menu {
                        if shelf != .gifs {
                            Button("Make a photo of her", systemImage: "sparkles") { creating = true }
                            Menu("Bring in your own", systemImage: "square.and.arrow.down") {
                                Button("From Photos", systemImage: "photo.on.rectangle") { picking = true }
                                Button("From Files", systemImage: "folder") { importingFiles = true }
                                if zipPhotoImport {
                                    Button("From a zip", systemImage: "archivebox") { importingZip = true }
                                        .disabled(addingZip)
                                }
                                Button("Paste", systemImage: "doc.on.clipboard") { paste() }
                                    .disabled(!UIPasteboard.general.hasImages && !UIPasteboard.general.contains(pasteboardTypes: [UTType.gif.identifier]))
                            }
                        }
                        if shelf != .stills {
                            Button("GIF from her photos", systemImage: "square.stack.3d.forward.dottedline") { makingGIF = true }
                            Button("GIF from a link", systemImage: "link") { linkingGIF = true }
                            Button("Paste a GIF", systemImage: "doc.on.clipboard") { paste() }
                                .disabled(!UIPasteboard.general.contains(pasteboardTypes: [UTType.gif.identifier]))
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(shelf == .gifs ? "New GIF" : "New captioned photo")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                GallerySelectionBar(
                    count: selected.count,
                    total: shown.count,
                    actionTitle: galleryCaptionPick ? "Make captions" : nil,
                    actionHint: "Opens the caption editor for the photos you picked",
                    onToggleAll: {
                        if selected.count == shown.count { selected = [] } else { selected = Set(shown.map(\.id)) }
                    },
                    onAction: makeCaptions,
                    onDelete: { pendingDelete = selected }
                )
            } else if !shown.isEmpty || shelf == .gifs {
                GridCountBar(text: "\(listed.count.formatted()) \(shelf == .gifs ? "GIF" : "Photo")\(listed.count == 1 ? "" : "s")",
                             filtered: heartedOnly,
                             leading: shelf == .gifs ? GridBarAction(title: "New GIF", symbol: "plus") { makingGIF = true } : nil) {
                    Toggle("Hearted only", systemImage: "heart", isOn: $heartedOnly)
                }
            }
        }
        .confirmationDialog(pendingDelete.count > 1 ? "Delete \(pendingDelete.count) captioned photos?" : "Delete this captioned photo?",
                            isPresented: Binding(get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                for photo in shown where pendingDelete.contains(photo.id) {
                    CaptionedPhotoFiles.delete(photo, context: context)
                }
                selected.subtract(pendingDelete)
                pendingDelete = []
                if selected.isEmpty { selecting = false }
            }
            Button("Cancel", role: .cancel) { pendingDelete = [] }
        } message: {
            Text("They're removed from this phone.")
        }
        .fullScreenCover(item: $viewing) { start in
            CaptionPhotoPager(startID: start.id, allowsEditing: true, shelf: shelf) { viewing = nil }
        }
        .photosPicker(isPresented: $picking, selection: $items, maxSelectionCount: 10, matching: .images)
        .onChange(of: items) {
            guard !items.isEmpty else { return }
            let picked = items
            Task {
                var loaded: [Data] = []
                for item in picked {
                    if let data = try? await item.loadTransferable(type: Data.self) { loaded.append(data) }
                }
                items = []
                ask(loaded)
            }
        }
        .fileImporter(isPresented: $importingFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            var loaded: [Data] = []
            for url in urls.prefix(10) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) { loaded.append(data) }
            }
            ask(loaded)
        }
        .fileImporter(isPresented: $importingZip, allowedContentTypes: [.zip]) { result in
            guard case .success(let url) = result else { return }
            readZip(url)
        }
        .sheet(item: $captioning) { session in
            NavigationStack {
                CaptionQueueView(photos: session.photos) { captioning = nil }
            }
        }
        .navigationDestination(isPresented: $creating) { CaptionEditor(photo: nil) }
        .navigationDestination(isPresented: $makingGIF) { GIFMakerView { made in makingGIF = false; open(made) } }
        #if DEBUG
        .task {
            // UI test: opens the GIF maker the way the + menu does.
            guard UITestHarness.screen == .studioGIF else { return }
            try? await Task.sleep(for: .seconds(2))
            UITestHarness.note("tapping Make a GIF (\(photos.count) photos in the library)")
            makingGIF = true
        }
        #endif
        .navigationDestination(isPresented: $linkingGIF) { GIFFromLinkView { made in linkingGIF = false; open(made) } }
        .navigationDestination(item: $editing) { photo in CaptionEditor(photo: photo) }
    }
}

extension CaptionedPhotosView {
    private func clearPending() {
        pending = []
        pendingGIF = nil
        pendingZip = nil
        pendingZipItems = []
        pendingZipTruncated = 0
    }

    /// Opens a new item once the screen that made it has closed.
    private func open(_ photo: CaptionedPhoto) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { editing = photo }
    }

    /// Straight from the clipboard (for example an image copied in Safari), without going through Photos.
    private func paste() {
        // A GIF on the clipboard stays animated.
        if let gif = UIPasteboard.general.data(forPasteboardType: UTType.gif.identifier), ImageImport.kind(gif) == .gif {
            pendingGIF = gif
            save()
            return
        }
        guard let image = UIPasteboard.general.image, let data = image.pngData() else {
            status = "There's no image on the clipboard."
            return
        }
        ask([data])
    }

    private func ask(_ loaded: [Data]) {
        guard !loaded.isEmpty else { return }
        pendingZip = nil
        pendingZipItems = []
        pendingZipTruncated = 0
        pending = loaded
        save()
    }

    private func makeCaptions() {
        let chosen = shown.filter { selected.contains($0.id) }
        selected = []
        selecting = false
        guard !chosen.isEmpty else { return }
        captioning = CaptionSession(photos: chosen)
    }

    /// Reads the zip off the main thread, then keeps its photos.
    private func readZip(_ url: URL) {
        guard zipPhotoImport, !addingZip else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        Task {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let loaded: (tooBig: Bool, data: Data?) = await Task.detached { () -> (tooBig: Bool, data: Data?) in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                if size > ZipPhotoImport.maxArchiveBytes { return (tooBig: true, data: nil) }
                return (tooBig: false, data: try? Data(contentsOf: url))
            }.value
            guard zipPhotoImport else { return }
            if loaded.tooBig {
                status = "That zip is too big to bring in at once."
            } else if let data = loaded.data {
                askZip(data)
            } else {
                status = "That zip couldn't be read."
            }
        }
    }

    private func askZip(_ data: Data) {
        guard zipPhotoImport, !addingZip else { return }
        do {
            let listing = try ZipPhotoImport.list(data)
            guard !listing.photos.isEmpty else {
                status = listing.oversized > 0 ? "Those photos are too big to bring in." : "That zip has no photos."
                return
            }
            pending = []
            pendingGIF = nil
            pendingZip = data
            pendingZipItems = listing.photos
            pendingZipTruncated = listing.truncated
            save()
        } catch ZipPhotoImport.Problem.tooBig {
            status = "That zip is too big to bring in at once."
        } catch ZipPhotoImport.Problem.notAZip {
            status = "That isn't a zip of photos."
        } catch {
            status = "That zip couldn't be read."
        }
    }

    private func save() {
        if pendingZip != nil { saveZip(); return }
        if let gif = pendingGIF {
            pendingGIF = nil
            guard let name = try? GIFTools.write(gif) else {
                status = "That GIF couldn't be read."
                return
            }
            let photo = CaptionedPhoto(request: "", caption: "", position: .bottom)
            photo.imported = true
            photo.isAnimated = true
            photo.plainFileName = name
            context.insert(photo)
            try? context.save()
            editing = photo
            return
        }
        let batch = pending
        pending = []
        var added: [CaptionedPhoto] = []
        for data in batch {
            guard let name = try? ChatController.importStudioPhoto(data) else { continue }
            let photo = CaptionedPhoto(request: "", caption: "", position: .bottom)
            photo.imported = true
            photo.plainFileName = name
            context.insert(photo)
            added.append(photo)
        }
        try? context.save()
        status = added.count == batch.count ? nil : "Some photos couldn't be read."
        // One photo opens straight away for its caption.
        if added.count == 1 { editing = added[0] }
    }

    /// Every image in the zip, one at a time.
    private func saveZip() {
        guard zipPhotoImport else {
            clearPending()
            status = "Zip import is off. Turn it on in her Info page > What she makes."
            return
        }
        guard let data = pendingZip else { return }
        let items = pendingZipItems
        let truncated = pendingZipTruncated
        pendingZip = nil
        pendingZipItems = []
        pendingZipTruncated = 0
        addingZip = true
        Task { @MainActor in
            var added: [CaptionedPhoto] = []
            var skipped = 0
            let now = Date()
            for (index, item) in items.enumerated() {
                status = "Adding \(index + 1) of \(items.count)…"
                await Task.yield()
                guard let bytes = ZipPhotoImport.bytes(item, in: data) else { skipped += 1; continue }
                let photo = CaptionedPhoto(request: "", caption: "", position: .bottom)
                photo.imported = true
                photo.createdAt = now.addingTimeInterval(TimeInterval(items.count - index))
                if ImageImport.kind(bytes) == .gif {
                    guard let name = try? GIFTools.write(bytes) else { skipped += 1; continue }
                    photo.isAnimated = true
                    photo.plainFileName = name
                } else {
                    guard let name = try? ChatController.importStudioPhoto(bytes) else { skipped += 1; continue }
                    photo.plainFileName = name
                }
                context.insert(photo)
                added.append(photo)
            }
            try? context.save()
            addingZip = false
            let leftOut = skipped + truncated
            if added.isEmpty {
                status = "Those photos couldn't be read."
            } else if leftOut > 0 {
                status = "Added \(added.count). \(leftOut) \(leftOut == 1 ? "was" : "were") left out."
            } else if added.count == 1 {
                status = nil
                editing = added[0]
            } else {
                status = galleryCaptionPick
                    ? "Added \(added.count) photos. Select the ones to caption."
                    : "Added \(added.count) photos."
            }
        }
    }
}

/// The photos he picked, opened in the same caption editor the chat uses after Send to Captions.
struct CaptionSession: Identifiable {
    let id = UUID()
    let photos: [CaptionedPhoto]
}

struct CaptionQueueView: View {
    let photos: [CaptionedPhoto]
    var onClose: () -> Void
    @State private var index = 0

    var body: some View {
        Group {
            if photos.indices.contains(index) {
                CaptionEditor(photo: photos[index])
                    .id(photos[index].id)
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done", action: onClose)
            }
            if photos.count > 1 {
                ToolbarItem(placement: .bottomBar) {
                    HStack {
                        Button("Previous") { index = max(0, index - 1) }
                            .disabled(index == 0)
                        Spacer()
                        Text("\(index + 1) of \(photos.count)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Photo \(index + 1) of \(photos.count)")
                        Spacer()
                        Button("Next") { index = min(photos.count - 1, index + 1) }
                            .disabled(index + 1 >= photos.count)
                    }
                }
            }
        }
    }
}

/// The bar under a gallery while photos are picked.
struct GallerySelectionBar: View {
    let count: Int
    let total: Int
    let actionTitle: String?
    var actionHint: String
    let onToggleAll: () -> Void
    let onAction: () -> Void
    /// Set where the picked photos can be deleted (it asks first).
    var onDelete: (() -> Void)? = nil

    var body: some View {
        HStack {
            Button(count == total && total > 0 ? "Select none" : "Select all", action: onToggleAll)
            Spacer()
            Text("\(count) selected")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            if let onDelete {
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                    .disabled(count == 0)
                    .accessibilityLabel("Delete the picked photos")
                    .padding(.trailing, actionTitle == nil ? 0 : 12)
            }
            if let actionTitle {
                Button(actionTitle, action: onAction)
                    .disabled(count == 0)
                    .accessibilityHint(actionHint)
            }
        }
        .font(.footnote.bold())
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }
}

struct StudioThumb: View {
    let fileName: String?
    /// Square corners for the Photos-style grids (rounded elsewhere).
    var square = false
    @State private var image: UIImage?

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(cornerRadius: square ? 0 : 8))
            .task(id: fileName) {
                image = nil
                guard let fileName else { return }
                image = await StudioThumbCache.thumbnail(fileName)
            }
    }
}

/// Small thumbnails for the Studio grids, read with ImageIO at thumbnail size (never the full
/// picture) off the main thread, and kept in a small memory cache, so a grid that lays out many
/// cells at once never decodes full-size pictures (up to 2048 px, 16 MB each) next to the chat model.
enum StudioThumbCache {
    static let maxPixels = 360
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 48 << 20
        return cache
    }()

    /// A file changed in place (a trimmed GIF): its next thumbnail is made again.
    static func forget(_ fileName: String) {
        cache.removeObject(forKey: fileName as NSString)
    }

    static func thumbnail(_ fileName: String) async -> UIImage? {
        let url = Storage.imagesDirectory.appending(path: fileName)
        #if DEBUG
        // UI test: how many cells asked for a picture at once, and what decoding them at full
        // size (as before) would have taken.
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            debugRequested += 1
            debugFullBytes += w * h * 4
            debugThumbBytes += min(w * h, maxPixels * maxPixels) * 4
        }
        #endif
        if let hit = cache.object(forKey: fileName as NSString) { return hit }
        let made: UIImage? = await Task.detached(priority: .userInitiated) {
            downsample(url)
        }.value
        if let made { cache.setObject(made, forKey: fileName as NSString, cost: Int(made.size.width * made.size.height * 4)) }
        return made
    }

    #if DEBUG
    static var debugRequested = 0
    static var debugFullBytes = 0
    static var debugThumbBytes = 0
    #endif

    /// Index 0 only, so a GIF in a gallery grid is its first frame at thumbnail size.
    static func downsample(_ url: URL) -> UIImage? {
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

/// The captioned-photo store holds stills and GIFs; each has its own gallery.
enum CaptionShelf {
    case all, stills, gifs

    func includes(_ photo: CaptionedPhoto) -> Bool {
        switch self {
        case .all: true
        case .stills: !photo.isAnimated
        case .gifs: photo.isAnimated
        }
    }

    var title: String {
        switch self {
        case .all, .stills: "Captioned photos"
        case .gifs: "GIFs"
        }
    }
}

/// Which photo the full-screen viewer opens on.
struct CaptionViewerStart: Identifiable {
    let id: UUID
}

/// Deleting a captioned photo: both of its files, then the record.
enum CaptionedPhotoFiles {
    @MainActor
    static func delete(_ photo: CaptionedPhoto, context: ModelContext) {
        for name in [photo.plainFileName, photo.fileName].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name))
        }
        context.delete(photo)
        try? context.save()
    }
}

/// Full screen across the captioned-photo gallery, photo first: swipe sideways through all of them
/// ("3 of 24"), tap to hide the buttons, swipe down to close. Edit pulls up a sheet over the photo;
/// caption changes redraw only the words, so the photo above updates without a new render.
struct CaptionPhotoPager: View {
    let startID: UUID
    var allowsEditing = false
    /// Swipes only through the shelf it was opened from (captioned stills or GIFs).
    var shelf: CaptionShelf = .all
    let onClose: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Query(sort: \CaptionedPhoto.createdAt, order: .reverse) private var photos: [CaptionedPhoto]
    @State private var index = 0
    /// The page the vertical pager rests on (kept in step with `index`).
    @State private var position: Int?
    @State private var zoomed = false
    @State private var chrome = true
    @State private var editing: CaptionedPhoto?
    @State private var confirmDelete = false

    private var pages: [CaptionedPhoto] {
        photos.filter { ($0.fileName ?? $0.plainFileName) != nil && shelf.includes($0) }
    }

    private var current: CaptionedPhoto? {
        pages.indices.contains(index) ? pages[index] : nil
    }

    var body: some View {
        let pages = pages
        // Flick up for the next one, down for the one before (his request, like Found and comics).
        // Close with the X.
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(pages.indices, id: \.self) { offset in
                    StudioStripPage(photo: pages[offset], loaded: MediaStrip.resident(index, count: pages.count).contains(offset),
                                    resetZoom: offset != index, onClose: onClose,
                                    onTap: { withAnimation(.easeInOut(duration: 0.2)) { chrome.toggle() } },
                                    onZoomed: { if offset == index { zoomed = $0 } })
                        .id(offset)
                        .containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position)
        .scrollIndicators(.hidden)
        // While the edit sheet is up, the photo under it stays put.
        .scrollDisabled(zoomed || editing != nil)
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            if chrome {
                HStack {
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(.white)
                            .padding(12).background(.white.opacity(0.15), in: .circle)
                    }
                    .accessibilityLabel("Close")
                    Spacer()
                    Text(MediaStrip.label(index: index, count: pages.count))
                        .font(.footnote.monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Color.clear.frame(width: 44, height: 44)
                }
                .padding()
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if chrome, allowsEditing, let photo = current {
                HStack {
                    Button {
                        chat.toggleHeart(photo, context: context, modelStore: modelStore)
                    } label: {
                        Image(systemName: photo.hearted ? "heart.fill" : "heart")
                            .foregroundStyle(photo.hearted ? Color.pink : Color.white)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(photo.hearted ? "Remove heart" : "Heart")
                    Spacer()
                    Button { editing = photo } label: {
                        Label(photo.isAnimated && photo.caption.isEmpty ? "Add words" : "Edit",
                              systemImage: photo.isAnimated ? "textformat" : "slider.horizontal.3")
                            .font(.body.weight(.semibold))
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(.white.opacity(0.15), in: .capsule)
                    }
                    .foregroundStyle(.white)
                    Spacer()
                    Button { confirmDelete = true } label: {
                        Image(systemName: "trash").foregroundStyle(.white).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Delete")
                }
                .font(.title3)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
                .transition(.opacity)
            }
        }
        .sheet(item: $editing) { photo in
            NavigationStack {
                CaptionEditor(photo: photo, compact: true)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { editing = nil } }
                    }
            }
            .presentationDetents([.medium, .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog("Delete this captioned photo?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let photo = current else { return }
                let wasLast = pages.count <= 1
                CaptionedPhotoFiles.delete(photo, context: context)
                if wasLast { onClose() } else { index = min(index, pages.count - 1) }
            }
        } message: {
            Text("It's removed from this phone.")
        }
        .onAppear {
            if let found = pages.firstIndex(where: { $0.id == startID }) { index = found }
            position = index
        }
        .onChange(of: position) { _, new in
            if let new, new != index { index = new }
        }
        .onChange(of: index) { _, new in
            zoomed = false
            if position != new { withAnimation { position = new } }
        }
        .statusBarHidden()
    }
}

private struct StudioStripPage: View {
    let photo: CaptionedPhoto
    let loaded: Bool
    var resetZoom: Bool
    var onClose: () -> Void
    var onTap: () -> Void = {}
    var onZoomed: (Bool) -> Void
    @State private var image: UIImage?

    /// Reloads when the caption is redrawn (a new file name) as well as when the page comes near.
    private var loadKey: String { "\(loaded)|\(photo.fileName ?? photo.plainFileName ?? "")" }

    var body: some View {
        ZStack {
            Color.black
            if loaded, let image {
                // No swipe-down close here: up and down turn the pages.
                ZoomableImage(image: image, onTap: onTap, onZoomed: onZoomed, resetZoom: resetZoom)
                    // A redrawn caption is a new picture: a fresh view fits it again.
                    .id(loadKey)
            } else if loaded {
                ProgressView().tint(.white)
            }
        }
        .task(id: loadKey) {
            guard loaded, let name = photo.fileName ?? photo.plainFileName else { image = nil; return }
            let url = Storage.imagesDirectory.appending(path: name)
            if photo.isAnimated {
                image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                    guard let data = try? Data(contentsOf: url) else { return nil }
                    return GIFTools.animatedImage(data)
                }.value
            } else {
                image = UIImage(contentsOfFile: url.path)
            }
        }
        .onDisappear { image = nil }
    }
}

/// Make or edit one captioned photo: his description, the caption (his words verbatim, or hers),
/// top or bottom, generate and regenerate. Changing the caption redraws it without rendering again.
struct CaptionEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings

    @State var photo: CaptionedPhoto?
    @State private var request = ""
    @State private var caption = ""
    @State private var position: CaptionOverlay.Position = .bottom
    @State private var style: CaptionOverlay.Style = .outline
    /// His last choice is kept for the next photo (t134u).
    @AppStorage("captionPlacement") private var lastPlacement = CaptionLayout.Placement.onPhoto.rawValue
    @AppStorage("captionBand") private var lastBand = CaptionLayout.Band.auto.rawValue
    @State private var placement: CaptionLayout.Placement = .onPhoto
    @State private var band: CaptionLayout.Band = .auto
    @State private var hint = ""
    @State private var plain: UIImage?
    @State private var baked: UIImage?
    @State private var progress: Double?
    @State private var writing = false
    @State private var status: String?
    @State private var viewing = false
    @State private var confirmDelete = false
    /// His imported caption list (his request): pick one; it's marked used when the photo is saved with it.
    @State private var captionList = CaptionListStore.shared
    @State private var pickingFromList = false
    /// The guided steps for a new picture (1 describe, 2 words, 3 where and make).
    @State private var step = 1
    /// Where the words would land while he drags on the photo.
    @State private var dragSpot: CaptionSpot?
    /// For GIFs: the plain GIF. The editor shows one still frame with the words live; they go on
    /// every frame once, when he leaves or taps Play (no looping preview, no re-encode per keystroke).
    @State private var gifData: Data?
    @State private var burning = false
    @Environment(\.scenePhase) private var scenePhase
    /// The picture job running now (kept so the background expiry can stop it).
    @State private var job: Task<Void, Never>?
    @State private var jobID = UUID()
    /// Stopped when the background time ran out: made again, same seed, when he's back.
    @State private var resumeSeed: UInt32??
    /// Set when the last picture failed or stalled: Try again uses the same seed.
    @State private var failedSeed: UInt32??

    /// In the full-screen viewer's sheet: the photo shows above the sheet, so no preview here, and
    /// Delete lives on the viewer.
    var compact = false

    init(photo: CaptionedPhoto?, compact: Bool = false) {
        _photo = State(initialValue: photo)
        self.compact = compact
    }

    private var busy: Bool { progress != nil || writing || chat.isBusy }
    /// Why each button can't run now (never a silently disabled button; see StudioReadiness).
    private var generateBlock: StudioReadiness.Block? {
        progress != nil || writing ? nil
            : StudioReadiness.generate(description: request, picture: modelStore.pictureReadiness, busy: chat.busyReason)
    }
    private var writeBlock: StudioReadiness.Block? {
        progress != nil || writing ? nil
            : StudioReadiness.write(imported: isImported, description: request, chatReady: modelStore.chatReady,
                                    visionReady: modelStore.visionState == .ready, busy: chat.busyReason)
    }

    @ViewBuilder private func blockRow(_ block: StudioReadiness.Block?) -> some View {
        if let block {
            Text(StudioReadiness.message(block)).font(.footnote).foregroundStyle(.orange)
            if case .busy = block {
                Button("Stop what she's doing") { chat.stop() }
            } else if StudioReadiness.offersDownload(block) {
                Button(downloadLabel(block)) { download(block) }
            }
        }
    }

    private func downloadLabel(_ block: StudioReadiness.Block) -> String {
        switch block {
        case .chatModel: "Download her chat model"
        case .visionModel: "Download \"Seeing your photos\""
        case .pictureModel(.failed): "Try the picture model download again"
        default: "Download the picture model"
        }
    }

    private func download(_ block: StudioReadiness.Block) {
        switch block {
        case .chatModel: modelStore.retry()
        case .visionModel: modelStore.startVisionDownload()
        case .pictureModel(.failed): modelStore.retryImage()
        case .pictureModel: modelStore.startImageDownload()
        default: break
        }
    }
    private var isImported: Bool { photo?.imported == true }

    /// A new picture made here starts as three short steps: describe it, add the words, style and
    /// make it. Once there's a picture, it's the normal editor with the photo on top.
    private var guided: Bool { photo == nil && !isImported && plain == nil && progress == nil && !compact }

    var body: some View {
        Form {
            if guided {
                guidedSections
            } else {
                editorSections
            }
        }
        .navigationTitle(compact ? "Edit" : (photo == nil ? "New captioned photo" : (photo?.isAnimated == true ? "GIF" : "Captioned photo")))
        .onChange(of: scenePhase) {
            if scenePhase == .background { burnGIF() }
            if scenePhase == .active, let seed = resumeSeed {
                resumeSeed = nil
                generate(seed: seed)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .onAppear { captionList.loadIfNeeded() }
        .onDisappear { burnGIF() }
        .sheet(isPresented: $pickingFromList) {
            NavigationStack {
                CaptionListPicker { picked in caption = picked }
            }
        }
        .toolbar {
            if let photo, !compact {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        chat.toggleHeart(photo, context: context, modelStore: modelStore)
                    } label: {
                        Image(systemName: photo.hearted ? "heart.fill" : "heart")
                    }
                    .accessibilityLabel(photo.hearted ? "Remove heart" : "Heart")
                }
            }
        }
        .fullScreenCover(isPresented: $viewing) {
            if let id = photo?.id {
                CaptionPhotoPager(startID: id) { viewing = false }
            } else if let baked {
                ImageViewer(image: baked, onKeepLook: nil) { viewing = false }
            }
        }
        .confirmationDialog("Delete this captioned photo?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
        }
    }

    /// "Where" and the look, as one row each: on the photo (top, middle, bottom) or in a band.
    @ViewBuilder private var styleRows: some View {
        Picker("Where", selection: Binding(
            get: { CaptionSpot(placement: placement, position: position) },
            set: { spot in
                placement = spot.placement
                if let at = spot.position { position = at }
            })) {
            ForEach(CaptionSpot.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .onChange(of: placement) { lastPlacement = placement.rawValue; rebake(save: true) }
        .onChange(of: position) { rebake(save: true) }
        if placement.isOffPhoto {
            Picker("Band color", selection: $band) {
                ForEach(CaptionLayout.Band.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: band) { lastBand = band.rawValue; rebake(save: true) }
            Text("The words sit in a band \(placement == .above ? "above" : "below") the photo, so none of it is covered.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Picker("Style", selection: $style) {
                ForEach(CaptionOverlay.Style.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: style) { rebake(save: true) }
        }
    }

    @ViewBuilder private var captionRows: some View {
        TextField("Words to put on it", text: $caption, axis: .vertical)
            .lineLimit(1...3)
            .onChange(of: caption) { rebake(save: true) }
        Button(captionList.ready.isEmpty ? "Pick from my list" : "Pick from my list (\(captionList.ready.count) left)",
               systemImage: "list.bullet.rectangle") { pickingFromList = true }
            .disabled(writing)
        Button(writing ? (chat.isLooking ? "Looking…" : "Writing…") : "Let her write it") { writeCaption() }
            .disabled(busy || writeBlock != nil)
        // Shown once when both buttons are held up by the same thing.
        blockRow(!isImported && writeBlock == generateBlock ? nil : writeBlock)
    }

    @ViewBuilder private var guidedSections: some View {
        switch step {
        case 1:
            Section {
                TextField("Describe the photo: framing, outfit, setting, pose", text: $request, axis: .vertical)
                    .lineLimit(3...6)
                Button("Next") { step = 2 }
                    .disabled(request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("1 of 3 · The photo")
            }
        case 2:
            Section {
                captionRows
                HStack {
                    Button("Back") { step = 1 }.buttonStyle(.borderless)
                    Spacer()
                    Button(caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Skip" : "Next") { step = 3 }
                        .buttonStyle(.borderless)
                        .disabled(writing)
                }
            } header: {
                Text("2 of 3 · The words")
            } footer: {
                Text("Type them, or let her write them from your description. You can change them later without making the picture again.")
            }
        default:
            Section {
                styleRows
            } header: {
                Text("3 of 3 · Where the words go")
            } footer: {
                Text("You can drag the words on the photo afterwards too. Changing them never makes the picture again.")
            }
            Section {
                Button("Make it") { generate(newSeed: false) }
                    .disabled(busy || generateBlock != nil)
                blockRow(generateBlock)
                Button("Back") { step = 2 }
                if let status {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("One picture: about 1 to 2 minutes, and the phone gets warm. You can leave Hope; it finishes in the background. Everyone in it is an adult.")
            }
        }
    }

    @ViewBuilder private var editorSections: some View {
        if !compact {
            Section {
                preview
            } footer: {
                if photo?.isAnimated == true {
                    Text("Drag up or down to move the words. They go on every frame when you close this or tap Play.")
                } else if plain != nil, progress == nil {
                    Text("Drag up or down on the photo to move the words.")
                }
            }
        } else if photo?.isAnimated == true {
            // The GIF plays above the sheet only after the words are put on, so show them here live.
            Section {
                preview.frame(maxHeight: 220)
            } footer: {
                Text("Drag up or down to move the words. They go on every frame when you tap Done.")
            }
        } else if progress != nil {
            // The photo above is the old one until the new picture is made.
            Section {
                HStack(spacing: 10) {
                    ProgressRing(fraction: chat.studioProgress ?? 0).frame(width: 28, height: 28)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(chat.pictureStatus ?? "Starting…").font(.footnote)
                    }
                    Spacer()
                    Button("Stop") { job?.cancel() }.font(.footnote)
                }
            }
        }
        if let source = photo?.sourceURL {
            Section("Saved from") {
                Text(source).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
            }
        }
        Section("Caption") {
            captionRows
            styleRows
        }
        if isImported {
            Section {
                TextField("What should the caption be about? (optional)", text: $hint, axis: .vertical)
                    .lineLimit(1...3)
            } header: {
                Text("Your photo")
            } footer: {
                Text(modelStore.visionState == .ready
                     ? "She looks at the photo on this phone, then writes the words for it."
                     : "To have her write one, download \"Seeing your photos\" in her Info page > Her mind. You can always type your own.")
            }
        } else {
            Section("The photo") {
                TextField("Describe the photo: framing, outfit, setting, pose", text: $request, axis: .vertical)
                    .lineLimit(2...5)
            }
        }
        Section {
            if !isImported {
                Button(plain == nil ? "Make it" : "Make a new picture (one render)") { generate(newSeed: plain != nil) }
                    .disabled(busy || generateBlock != nil)
                blockRow(generateBlock)
                if let seed = failedSeed, generateBlock == nil, progress == nil {
                    Button("Try again") { generate(seed: seed) }
                }
            }
            if let status {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        } footer: {
            Text(isImported
                 ? "Kept inside Hope only, never saved to Photos. The words are drawn on; the photo itself isn't changed."
                 : "A new picture takes about 1 to 2 minutes and warms the phone. Changing the words never makes it again. Kept inside Hope; everyone in it is an adult.")
        }
        if photo != nil, !compact {
            Section {
                Button("Delete", role: .destructive) { confirmDelete = true }
            }
        }
    }

    @ViewBuilder private var preview: some View {
        ZStack {
            Color(white: 0.1)
            if let baked {
                GeometryReader { geo in
                    Image(uiImage: baked).resizable().scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .onTapGesture { openFullScreen() }
                        // Drag the words into place: top, middle or bottom, or past an edge for a band.
                        .gesture(DragGesture(minimumDistance: 10)
                            .onChanged { value in
                                guard progress == nil, plain != nil else { return }
                                dragSpot = CaptionSpot.forDrag(fraction: value.location.y / max(1, geo.size.height))
                            }
                            .onEnded { _ in
                                guard let spot = dragSpot else { return }
                                dragSpot = nil
                                placement = spot.placement
                                if let at = spot.position { position = at }
                            })
                        .overlay(alignment: .top) {
                            if let dragSpot {
                                Text(dragSpot.label)
                                    .font(.footnote.bold())
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(.black.opacity(0.7), in: .capsule)
                                    .foregroundStyle(.white)
                                    .offset(y: dragSpot.guideFraction * geo.size.height - 14)
                                    .allowsHitTesting(false)
                            }
                        }
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Opens the photo full screen. Drag up or down to move the words.")
            } else {
                Image(systemName: "text.below.photo").font(.largeTitle).foregroundStyle(.secondary)
            }
            if photo?.isAnimated == true, !compact {
                Button { openFullScreen() } label: {
                    HStack(spacing: 5) {
                        if burning { ProgressView().controlSize(.mini).tint(.white) } else { Image(systemName: "play.fill") }
                        Text("Play")
                    }
                    .font(.footnote.bold())
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.black.opacity(0.6), in: .capsule)
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(burning)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(10)
            }
            if progress != nil {
                VStack(spacing: 6) {
                    ProgressRing(fraction: chat.studioProgress ?? 0).frame(width: 56, height: 56)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(chat.pictureStatus ?? "Starting…").font(.caption).foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3).background(.black.opacity(0.5), in: .capsule)
                    }
                    Button("Stop") { job?.cancel() }.font(.caption).buttonStyle(.borderedProminent).tint(.secondary)
                }
            }
        }
        .aspectRatio(previewAspect, contentMode: .fit)
        .listRowInsets(EdgeInsets())
    }

    private func url(_ name: String) -> URL { Storage.imagesDirectory.appending(path: name) }

    private var previewAspect: CGFloat {
        guard let image = baked ?? plain, image.size.height > 0 else { return 1 }
        return min(max(image.size.width / image.size.height, 0.5), 2)
    }

    private func load() {
        if plain == nil, photo?.caption.isEmpty ?? true {
            placement = CaptionLayout.Placement(rawValue: lastPlacement) ?? .onPhoto
            band = CaptionLayout.Band(rawValue: lastBand) ?? .auto
        }
        guard let photo, plain == nil else { return }
        request = photo.request
        caption = photo.caption
        position = photo.position
        style = photo.style
        if !photo.caption.isEmpty {
            placement = photo.placement
            band = photo.band
        }
        if photo.isAnimated {
            // Only the first frame is decoded here; the GIF itself plays only full screen.
            gifData = photo.plainFileName.flatMap { try? Data(contentsOf: url($0)) }
            plain = gifData.flatMap { GIFTools.frames($0, maxSide: 1024)?.images.first }.map { UIImage(cgImage: $0) }
            baked = plain.map { stillWithWords($0) }
            return
        }
        plain = photo.plainFileName.flatMap { UIImage(contentsOfFile: url($0).path) }
        baked = photo.fileName.flatMap { UIImage(contentsOfFile: url($0).path) } ?? plain
    }

    private func writeCaption() {
        writing = true
        status = nil
        // Short (a few seconds): the background time covers it if he leaves.
        let id = jobID
        BackgroundRender.shared.begin(job: id, work: .caption, seed: nil) {}
        Task {
            defer {
                writing = false
                BackgroundRender.shared.end(job: id, produced: false, keepQueued: false)
            }
            do {
                let instruction: String
                if let photo, photo.imported, let file = photo.plainFileName {
                    // She looks once (on this phone, with the adult check); what she saw stays hidden.
                    let seen: String
                    if let known = photo.seenDescription {
                        seen = known
                    } else {
                        seen = try await chat.studioSee(file, modelStore: modelStore)
                        photo.seenDescription = seen
                        try? context.save()
                    }
                    instruction = CaptionOverlay.writeOnPhotoInstruction(seen: seen, hint: hint)
                } else {
                    instruction = CaptionOverlay.writeInstruction(description: request)
                }
                let raw = try await chat.studioText(
                    instruction: instruction,
                    maxTokens: 40, context: context, modelStore: modelStore, settings: settings
                )
                if let written = CaptionOverlay.cleanWritten(raw) {
                    caption = written
                } else {
                    status = "She couldn't think of one. Try again or type your own."
                }
            } catch ChatController.PictureError.refused where isImported {
                // The vision check found (or couldn't rule out) someone under 18: the photo is removed.
                delete()
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func generate(newSeed: Bool) {
        let words = CaptionOverlay.verbatim(caption)
        // The adult-only check sees the caption too.
        if ImagePrompt.mentionsMinor(words) {
            status = "She can't make that. Everyone has to be an adult."
            return
        }
        progress = 0
        status = nil
        let seed: UInt32? = newSeed ? UInt32.random(in: 1...UInt32.max) : photo?.seed.map { UInt32(truncatingIfNeeded: $0) }
        generate(seed: seed)
    }

    /// Makes the picture; keeps going when he leaves the app, with a "ready" notice when done.
    private func generate(seed: UInt32?) {
        let words = CaptionOverlay.verbatim(caption)
        guard !ImagePrompt.mentionsMinor(words) else { return }
        progress = 0
        status = nil
        failedSeed = nil
        let description = request
        let id = jobID
        let stopped = StopFlag()
        BackgroundRender.shared.begin(job: id, work: .caption, seed: seed) {
            stopped.value = true
            job?.cancel()
        }
        let cancelFlag = StopFlag()
        JobCenter.shared.track(id, kind: .caption, title: description.isEmpty ? "Captioned photo" : String(description.prefix(40)),
                               cancel: { cancelFlag.value = true; job?.cancel() })
        job = Task {
            var produced = false
            defer {
                progress = nil
                job = nil
                BackgroundRender.shared.end(job: id, produced: produced, keepQueued: false)
                if stopped.value {
                    status = NightMode.leftAppNote
                    resumeSeed = .some(seed)
                    JobCenter.shared.setAside(id, detail: NightMode.leftAppNote)
                } else if produced {
                    JobCenter.shared.finish(id, .done)
                } else if !cancelFlag.value {
                    JobCenter.shared.finish(id, failedSeed != nil ? .failed : .cancelled, reason: status ?? "Stopped.")
                }
            }
            do {
                let (image, used) = try await JobCenter.$current.withValue(id) {
                    try await chat.studioPicture(
                        scene: description, request: description, seed: seed,
                        fixedChatPhoto: FeatureFlags.chatPhotoFixOn, context: context, modelStore: modelStore
                    )
                }
                let target = photo ?? {
                    let made = CaptionedPhoto(request: description, caption: words, position: position)
                    made.placement = placement
                    made.band = band
                    context.insert(made)
                    return made
                }()
                photo = target
                target.request = description
                target.seed = Int(used)
                target.recipeData = chat.lastPhotoRecipeData
                let plainImage = UIImage(cgImage: image)
                if let old = target.plainFileName { try? FileManager.default.removeItem(at: url(old)) }
                target.plainFileName = try write(plainImage)
                plain = plainImage
                rebake(save: true)
                produced = true
            } catch {
                if !stopped.value, !(error is CancellationError) {
                    status = "The photo didn't come out: \(error.localizedDescription)"
                    failedSeed = .some(seed)
                }
            }
        }
    }

    /// Redraws the caption on the plain picture; with `save`, replaces the saved captioned file.
    private func rebake(save: Bool) {
        if photo?.isAnimated == true {
            // Live on the still frame only; burnGIF puts it on every frame later.
            if let plain { baked = stillWithWords(plain) }
            return
        }
        guard let plain else { return }
        let words = CaptionOverlay.verbatim(caption)
        let image = CaptionRenderer.bake(plain, text: words, position: position, style: style, placement: placement, band: band)
        baked = image
        guard save, let photo else { return }
        photo.caption = words
        CaptionListStore.shared.markUsed(words)
        photo.position = position
        photo.style = style
        photo.placement = placement
        photo.band = band
        if let name = try? write(image) {
            if let old = photo.fileName { try? FileManager.default.removeItem(at: url(old)) }
            photo.fileName = name
        }
        try? context.save()
    }

    /// The words on one still frame, as they will look on every frame of the GIF.
    private func stillWithWords(_ frame: UIImage) -> UIImage {
        let words = CaptionOverlay.verbatim(caption)
        guard !words.isEmpty else { return frame }
        return CaptionRenderer.bake(frame, text: words, position: position, style: style, placement: placement, band: band)
    }

    /// Full screen plays the GIF, so the words go on every frame first.
    private func openFullScreen() {
        if photo?.isAnimated == true {
            burnGIF { viewing = true }
        } else {
            viewing = true
        }
    }

    /// GIFs: puts the words on every frame (off the main thread, once) and replaces the saved
    /// captioned GIF. Skipped when nothing changed since the last time. The newest burn wins.
    private func burnGIF(then done: (() -> Void)? = nil) {
        guard let photo, photo.isAnimated, let gifData else { done?(); return }
        let words = CaptionOverlay.verbatim(caption)
        let position = position, style = style, placement = placement, band = band
        let nothingOn = words.isEmpty && photo.caption.isEmpty && photo.fileName == nil
        let same = words == photo.caption && position == photo.position && style == photo.style
            && placement == photo.placement && band == photo.band && (words.isEmpty == (photo.fileName == nil))
        guard !nothingOn, !same else { done?(); return }
        photo.caption = words
        CaptionListStore.shared.markUsed(words)
        photo.position = position
        photo.style = style
        photo.placement = placement
        photo.band = band
        let context = context
        try? context.save()
        let token = UUID()
        GIFCaptionBurn.latest[photo.id] = token
        burning = true
        Task { @MainActor in
            let made: Data? = words.isEmpty ? nil : await Task.detached(priority: .userInitiated) {
                GIFTools.captioned(gifData, text: words, position: position, style: style, placement: placement, band: band)
            }.value
            guard GIFCaptionBurn.latest[photo.id] == token else { return }
            GIFCaptionBurn.latest[photo.id] = nil
            let old = photo.fileName
            if words.isEmpty {
                photo.fileName = nil
            } else if let made, let name = try? GIFTools.write(made) {
                photo.fileName = name
            }
            if let old, old != photo.fileName {
                try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: old))
            }
            try? context.save()
            burning = false
            done?()
        }
    }

    /// Writes a picture inside the app only, with complete file protection. Never to Photos.
    private func write(_ image: UIImage) throws -> String {
        guard let data = image.pngData() else { throw ImageEngine.ImageError.noImage }
        let name = "studio-\(UUID().uuidString).png"
        let target = url(name)
        try data.write(to: target, options: [.atomic, .completeFileProtection])
        Storage.protect(target)
        return name
    }

    private func delete() {
        guard let photo else { return }
        for name in [photo.plainFileName, photo.fileName].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: url(name))
        }
        context.delete(photo)
        try? context.save()
        dismiss()
    }
}

/// Set when the background time ran out, so the job knows it was stopped rather than failed.
@MainActor final class StopFlag { var value = false }

/// The newest caption burn for each GIF, so an older one finishing late never replaces it.
@MainActor enum GIFCaptionBurn {
    static var latest: [UUID: UUID] = [:]
}

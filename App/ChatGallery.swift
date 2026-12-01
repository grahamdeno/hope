import SwiftUI
import SwiftData
import UIKit
import ImageIO
import HopeCore

/// Every photo she has sent in the chat, newest first, in a grid. Cells load small ImageIO
/// thumbnails only when they scroll into view (StudioThumbCache: never the full picture, and a
/// capped cache), so a long history doesn't decode hundreds of full-size photos at once.
struct ChatGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Query private var photos: [ChatMessage]
    /// Closes the gallery and scrolls the chat to that message.
    let onJump: (UUID) -> Void
    @State private var opened: GalleryStart?

    init(onJump: @escaping (UUID) -> Void) {
        self.onJump = onJump
        let hers = ChatRole.assistant.rawValue
        _photos = Query(filter: #Predicate<ChatMessage> { $0.isSetup == false && $0.roleRaw == hers && $0.imageFileName != nil },
                        sort: \ChatMessage.createdAt, order: .reverse)
    }

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 2)]

    var body: some View {
        Group {
            if photos.isEmpty {
                ContentUnavailableView("No photos yet", systemImage: "photo.on.rectangle",
                                       description: Text("Photos she sends you show up here."))
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(Array(photos.enumerated()), id: \.element.id) { index, message in
                            if let name = message.imageFileName {
                                Button { opened = GalleryStart(index: index) } label: {
                                    GalleryCell(fileName: name, animated: message.imageIsAnimated, hearted: message.hearted)
                                }
                                .contextMenu {
                                    Button(message.hearted ? "Remove heart" : "Heart", systemImage: message.hearted ? "heart.slash" : "heart") {
                                        chat.toggleHeart(message, context: context)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Photo from \(message.createdAt.formatted(date: .abbreviated, time: .shortened))")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Her photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
        }
        .fullScreenCover(item: $opened) { start in
            GalleryPager(items: photos.compactMap { m in m.imageFileName.map { GalleryItem(id: m.id, fileName: $0, date: m.createdAt, hearted: m.hearted) } },
                         index: start.index,
                         onJump: { id in
                             opened = nil
                             onJump(id)
                         },
                         onHeart: { id in
                             if let message = photos.first(where: { $0.id == id }) { chat.toggleHeart(message, context: context) }
                         },
                         onClose: { opened = nil })
        }
        #if DEBUG
        .task {
            if UITestHarness.opensPager, !photos.isEmpty {
                try? await Task.sleep(for: .seconds(2))
                opened = GalleryStart(index: 0)
                // Swipe through a stretch of photos the way his thumb would.
                for step in 1..<min(photos.count, 12) {
                    try? await Task.sleep(for: .milliseconds(600))
                    NotificationCenter.default.post(name: GalleryPager.debugAdvance, object: step)
                }
            }
        }
        #endif
    }
}

struct GalleryStart: Identifiable {
    let index: Int
    var id: Int { index }
}

struct GalleryItem: Identifiable, Equatable {
    let id: UUID
    let fileName: String
    let date: Date
    var hearted: Bool = false
}

private struct GalleryCell: View {
    let fileName: String
    let animated: Bool
    var hearted: Bool = false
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
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 4) {
                    if hearted {
                        Image(systemName: "heart.fill").font(.caption2).foregroundStyle(.pink)
                            .padding(3).background(.black.opacity(0.6), in: .rect(cornerRadius: 3))
                    }
                    if animated {
                        Text("GIF").font(.caption2.bold()).padding(3).background(.black.opacity(0.6), in: .rect(cornerRadius: 3))
                    }
                }
                .padding(4)
            }
            .contentShape(Rectangle())
            // Loaded when the cell appears, dropped when it scrolls away (the cache keeps recent ones).
            .task(id: fileName) { image = await StudioThumbCache.thumbnail(fileName) }
            .onDisappear { image = nil }
    }
}

/// Full screen, swipe between her photos. Each page decodes its photo at screen size when it
/// shows and lets go of it when it leaves, so only a few are ever in memory.
struct GalleryPager: View {
    let items: [GalleryItem]
    @State var index: Int
    let onJump: (UUID) -> Void
    var onHeart: ((UUID) -> Void)? = nil
    let onClose: () -> Void
    @State private var sharing: URL?
    @State private var saving: URL?
    @State private var hearted: Set<UUID> = []

    #if DEBUG
    static let debugAdvance = Notification.Name("GalleryPager.debugAdvance")
    #endif

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                GalleryPage(fileName: item.fileName)
                    .tag(offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Color.black.ignoresSafeArea())
        .onAppear { hearted = Set(items.filter(\.hearted).map(\.id)) }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            HStack {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.title3.bold()).padding(12).background(.black.opacity(0.5), in: .circle)
                }
                .accessibilityLabel("Close")
                Spacer()
                if items.indices.contains(index) {
                    Text("\(index + 1) of \(items.count)").font(.footnote).foregroundStyle(.white.opacity(0.8))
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
            if let item = current {
                Button { onJump(item.id) } label: {
                    Label(item.date.formatted(date: .abbreviated, time: .shortened), systemImage: "text.bubble")
                        .font(.footnote.bold())
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.black.opacity(0.55), in: .capsule)
                }
                .foregroundStyle(.white)
                .padding(.bottom, 40)
                .accessibilityLabel("Show in chat")
            }
        }
        .sheet(item: Binding(get: { sharing.map(SheetURL.init) }, set: { sharing = $0?.url })) { sheet in
            ShareSheet(url: sheet.url)
        }
        .sheet(item: Binding(get: { saving.map(SheetURL.init) }, set: { saving = $0?.url })) { sheet in
            SaveToFiles(url: sheet.url)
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
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(MagnifyGesture()
                        .onChanged { scale = min(5, max(1, lastScale * $0.magnification)) }
                        .onEnded { _ in lastScale = scale })
                    .onTapGesture(count: 2) {
                        withAnimation { scale = scale > 1 ? 1 : 2.5 }
                        lastScale = scale
                    }
                    .accessibilityLabel("Photo")
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: fileName) {
            let url = Storage.imagesDirectory.appending(path: fileName)
            let side = Int(max(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * UIScreen.main.scale)
            image = await Task.detached(priority: .userInitiated) { GalleryPage.decode(url, maxPixels: side) }.value
        }
        .onDisappear {
            image = nil
            scale = 1
            lastScale = 1
        }
    }

    /// The photo at screen size (a GIF shows its first frame here; it plays in the chat).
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

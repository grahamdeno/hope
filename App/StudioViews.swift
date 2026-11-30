import SwiftUI
import SwiftData
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import HopeCore

/// Things made with her outside the chat. Everything stays inside Hope: no export, no Photos.
struct StudioView: View {
    var body: some View {
        NavigationStack {
            List {
                NavigationLink {
                    CaptionedPhotosView()
                } label: {
                    Label("Captioned photos", systemImage: "text.below.photo")
                }
                NavigationLink {
                    ComicsListView()
                } label: {
                    Label("Comics", systemImage: "rectangle.split.2x2")
                }
            }
            .navigationTitle("Studio")
        }
    }
}

/// The gallery of captioned photos: ones made here, and his own photos brought in from Photos,
/// Files or the clipboard (kept inside Hope only, never saved back to Photos).
struct CaptionedPhotosView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \CaptionedPhoto.createdAt, order: .reverse) private var photos: [CaptionedPhoto]
    @State private var editing: CaptionedPhoto?
    @State private var creating = false
    @State private var picking = false
    @State private var items: [PhotosPickerItem] = []
    @State private var importingFiles = false
    @State private var pending: [Data] = []
    @State private var confirmAdult = false
    @State private var status: String?

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 6)]

    var body: some View {
        ScrollView {
            if let status {
                Text(status).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            }
            if photos.isEmpty {
                ContentUnavailableView("No captioned photos yet", systemImage: "text.below.photo",
                                       description: Text("Describe a photo of her and the words to put on it, or bring in one of yours with +."))
                    .padding(.top, 80)
            }
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(photos) { photo in
                    Button { editing = photo } label: {
                        StudioThumb(fileName: photo.fileName ?? photo.plainFileName)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
        .navigationTitle("Captioned photos")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Make a photo of her", systemImage: "sparkles") { creating = true }
                    Button("From Photos", systemImage: "photo.on.rectangle") { picking = true }
                    Button("From Files", systemImage: "folder") { importingFiles = true }
                    Button("Paste", systemImage: "doc.on.clipboard") { paste() }
                        .disabled(!UIPasteboard.general.hasImages)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New captioned photo")
            }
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
        .confirmationDialog(pending.count > 1 ? "Add these \(pending.count) photos?" : "Add this photo?",
                            isPresented: $confirmAdult, titleVisibility: .visible) {
            Button(pending.count > 1 ? "Yes, anyone in them is an adult (18+)" : "Yes, anyone in it is an adult (18+)") { save() }
            Button("Cancel", role: .cancel) { pending = [] }
        } message: {
            Text("Only photos where everyone is an adult. They stay inside Hope and are never saved to Photos.")
        }
        .navigationDestination(isPresented: $creating) { CaptionEditor(photo: nil) }
        .navigationDestination(item: $editing) { photo in CaptionEditor(photo: photo) }
    }
}

extension CaptionedPhotosView {
    /// Straight from the clipboard (for example an image copied in Safari), without going through Photos.
    private func paste() {
        guard let image = UIPasteboard.general.image, let data = image.pngData() else {
            status = "There's no image on the clipboard."
            return
        }
        ask([data])
    }

    private func ask(_ loaded: [Data]) {
        guard !loaded.isEmpty else { return }
        pending = loaded
        confirmAdult = true
    }

    private func save() {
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
}

struct StudioThumb: View {
    let fileName: String?
    var body: some View {
        Color(white: 0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let fileName, let image = UIImage(contentsOfFile: Storage.imagesDirectory.appending(path: fileName).path) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(cornerRadius: 8))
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
    @State private var hint = ""
    @State private var plain: UIImage?
    @State private var baked: UIImage?
    @State private var progress: Double?
    @State private var writing = false
    @State private var status: String?
    @State private var viewing = false
    @State private var confirmDelete = false

    init(photo: CaptionedPhoto?) {
        _photo = State(initialValue: photo)
    }

    private var busy: Bool { progress != nil || writing || chat.isBusy }
    private var isImported: Bool { photo?.imported == true }

    var body: some View {
        Form {
            Section {
                preview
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
                         : "To have her write one, download \"Seeing your photos\" in Settings > Model. You can always type your own.")
                }
            } else {
                Section("The photo") {
                    TextField("Describe the photo: framing, outfit, setting, pose", text: $request, axis: .vertical)
                        .lineLimit(2...5)
                }
            }
            Section("Caption") {
                TextField("Words to put on it", text: $caption, axis: .vertical)
                    .lineLimit(1...3)
                    .onChange(of: caption) { rebake(save: true) }
                Button(writing ? (chat.isLooking ? "Looking…" : "Writing…") : "Let her write it") { writeCaption() }
                    .disabled(busy || (isImported ? modelStore.visionState != .ready : request.trimmingCharacters(in: .whitespaces).isEmpty))
                Picker("Placement", selection: $position) {
                    ForEach(CaptionOverlay.Position.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: position) { rebake(save: true) }
                Picker("Style", selection: $style) {
                    ForEach(CaptionOverlay.Style.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: style) { rebake(save: true) }
            }
            Section {
                if !isImported {
                    Button(plain == nil ? "Generate" : "Regenerate") { generate(newSeed: plain != nil) }
                        .disabled(busy || modelStore.imageState != .ready || request.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let status {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text(isImported
                     ? "Kept inside Hope only, never saved to Photos. The words are drawn on; the photo itself isn't changed."
                     : "Made on this phone and kept inside Hope. Everyone in it is an adult. The words are drawn on after the picture is made.")
            }
            if photo != nil {
                Section {
                    Button("Delete", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .navigationTitle(photo == nil ? "New captioned photo" : "Captioned photo")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .fullScreenCover(isPresented: $viewing) {
            if let baked {
                ImageViewer(image: baked, onKeepLook: nil) { viewing = false }
            }
        }
        .confirmationDialog("Delete this captioned photo?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
        }
    }

    @ViewBuilder private var preview: some View {
        ZStack {
            Color(white: 0.1)
            if let baked {
                Image(uiImage: baked).resizable().scaledToFit()
                    .onTapGesture { viewing = true }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Opens the photo full screen")
            } else {
                Image(systemName: "text.below.photo").font(.largeTitle).foregroundStyle(.secondary)
            }
            if progress != nil {
                ProgressRing(fraction: chat.studioProgress ?? 0).frame(width: 56, height: 56)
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
        guard let photo, plain == nil else { return }
        request = photo.request
        caption = photo.caption
        position = photo.position
        style = photo.style
        plain = photo.plainFileName.flatMap { UIImage(contentsOfFile: url($0).path) }
        baked = photo.fileName.flatMap { UIImage(contentsOfFile: url($0).path) } ?? plain
    }

    private func writeCaption() {
        writing = true
        status = nil
        Task {
            defer { writing = false }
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
        let description = request
        let seed: UInt32? = newSeed ? UInt32.random(in: 1...UInt32.max) : photo?.seed.map { UInt32(truncatingIfNeeded: $0) }
        Task {
            defer { progress = nil }
            do {
                let (image, used) = try await chat.studioPicture(
                    scene: description, request: description, seed: seed, context: context, modelStore: modelStore
                )
                let target = photo ?? {
                    let made = CaptionedPhoto(request: description, caption: words, position: position)
                    context.insert(made)
                    return made
                }()
                photo = target
                target.request = description
                target.seed = Int(used)
                let plainImage = UIImage(cgImage: image)
                if let old = target.plainFileName { try? FileManager.default.removeItem(at: url(old)) }
                target.plainFileName = try write(plainImage)
                plain = plainImage
                rebake(save: true)
            } catch {
                status = "The photo didn't come out: \(error.localizedDescription)"
            }
        }
    }

    /// Redraws the caption on the plain picture; with `save`, replaces the saved captioned file.
    private func rebake(save: Bool) {
        guard let plain else { return }
        let words = CaptionOverlay.verbatim(caption)
        let image = CaptionRenderer.bake(plain, text: words, position: position, style: style)
        baked = image
        guard save, let photo else { return }
        photo.caption = words
        photo.position = position
        photo.style = style
        if let name = try? write(image) {
            if let old = photo.fileName { try? FileManager.default.removeItem(at: url(old)) }
            photo.fileName = name
        }
        try? context.save()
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

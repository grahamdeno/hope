import SwiftUI
import SwiftData
import UIKit
import UniformTypeIdentifiers
import HopeCore

/// Studio > Captioned photos > Make a GIF: 2 to 20 pictures from the library, or a sequence of
/// variations of one of her photos (same seed, one small change per frame). Frame timing, looping
/// and a caption on every frame. The GIF is written into Hope's protected library only.
struct GIFMakerView: View {
    var onMade: (CaptionedPhoto) -> Void

    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @State private var photos: [CaptionedPhoto] = []

    enum Mode: String, CaseIterable { case library = "From the library", variations = "Variations" }
    @State private var mode: Mode = .library
    @State private var selected: [UUID] = []
    @State private var base: UUID?
    @AppStorage("gifVariationLines") private var variationLines = ""
    @State private var frameCount = 4
    @State private var delay = 0.4
    @State private var loops = 0
    @State private var caption = ""
    @State private var position: CaptionOverlay.Position = .bottom
    @State private var style: CaptionOverlay.Style = .outline
    @AppStorage("captionPlacement") private var placementRaw = CaptionLayout.Placement.onPhoto.rawValue
    @AppStorage("captionBand") private var bandRaw = CaptionLayout.Band.auto.rawValue
    private var placement: CaptionLayout.Placement { CaptionLayout.Placement(rawValue: placementRaw) ?? .onPhoto }
    private var band: CaptionLayout.Band { CaptionLayout.Band(rawValue: bandRaw) ?? .auto }
    @State private var working: String?
    @State private var status: String?
    @State private var task: Task<Void, Never>?

    private let columns = [GridItem(.adaptive(minimum: 80), spacing: 4)]
    private var madeHere: [CaptionedPhoto] { photos.filter { !$0.imported && $0.seed != nil && !$0.request.isEmpty } }
    private var changes: [String] {
        variationLines.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private var canMake: Bool {
        guard working == nil else { return false }
        switch mode {
        case .library: return (2...20).contains(selected.count)
        case .variations: return base != nil && modelStore.imageState == .ready && !chat.isBusy
        }
    }

    var body: some View {
        // Pushed from Captioned photos (+ > Make a GIF), the old Form with a LazyVGrid in a row and
        // an @Query got the main thread stuck in an endless update loop (CI sample: layoutSubviews
        // re-running GIFMakerView.body and its query fetch, over and over), so iOS killed the app.
        // Now a plain ScrollView, and the photos are read once.
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                NavigationLink {
                    GIFFromLinkView { _ in }
                } label: {
                    Label("GIF from a Reddit post or link", systemImage: "link")
                }
                Picker("Frames", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                if mode == .library {
                    GIFBlock(title: "Pick 2 to 20, in order (\(selected.count) picked)") {
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(photos) { photo in
                                Button { toggle(photo.id) } label: {
                                    StudioThumb(fileName: photo.plainFileName ?? photo.fileName)
                                        .overlay(alignment: .topTrailing) {
                                            if let index = selected.firstIndex(of: photo.id) {
                                                Text("\(index + 1)").font(.caption.bold()).foregroundStyle(.white)
                                                    .frame(width: 22, height: 22).background(.tint, in: .circle).padding(4)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(selected.contains(photo.id) ? "Frame \((selected.firstIndex(of: photo.id) ?? 0) + 1)" : "Add as a frame")
                            }
                        }
                    }
                } else {
                    GIFBlock(title: "Same seed, a small change per frame",
                             footer: "Each frame keeps her seed and the photo's description; the lines you write here (kept on this phone only) are used in turn. Rendering takes a while per frame.") {
                        if madeHere.isEmpty {
                            Text("Make a photo of her here first; its seed keeps every frame alike.").foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(madeHere) { photo in
                                Button { base = photo.id } label: {
                                    StudioThumb(fileName: photo.plainFileName ?? photo.fileName)
                                        .overlay {
                                            if base == photo.id { RoundedRectangle(cornerRadius: 8).stroke(.tint, lineWidth: 3) }
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Stepper("Frames: \(frameCount)", value: $frameCount, in: 2...12)
                        TextField("One small change per frame (optional)", text: $variationLines, axis: .vertical)
                            .lineLimit(2...8)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                GIFBlock(title: "Timing") {
                    Text("Each frame: \(delay.formatted(.number.precision(.fractionLength(2)))) s")
                    Slider(value: $delay, in: 0.05...2, step: 0.05)
                    Stepper(loops == 0 ? "Loops forever" : "Plays \(loops) time\(loops == 1 ? "" : "s")", value: $loops, in: 0...10)
                }
                GIFBlock(title: "Caption (on every frame)") {
                    TextField("Words to put on it", text: $caption, axis: .vertical).lineLimit(1...3)
                        .textFieldStyle(.roundedBorder)
                    Picker("Caption", selection: $placementRaw) {
                        ForEach(CaptionLayout.Placement.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    if placement.isOffPhoto {
                        Picker("Band color", selection: $bandRaw) {
                            ForEach(CaptionLayout.Band.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                        }
                        .pickerStyle(.segmented)
                    } else {
                        Picker("Position", selection: $position) {
                            ForEach(CaptionOverlay.Position.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Picker("Style", selection: $style) {
                            ForEach(CaptionOverlay.Style.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                GIFBlock(footer: "Kept inside Hope only, never saved to Photos or shared.") {
                    if let working {
                        HStack {
                            ProgressView()
                            Text(working)
                            Spacer()
                            Button("Stop") { task?.cancel() }
                        }
                    } else {
                        Button("Make GIF") { make() }
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
                            .disabled(!canMake)
                    }
                    if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Make a GIF")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Read once, not through @Query: nothing here changes the library while it's open.
            let descriptor = FetchDescriptor<CaptionedPhoto>(predicate: #Predicate { $0.isAnimated == false },
                                                             sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
            photos = (try? context.fetch(descriptor)) ?? []
            #if DEBUG
            if UITestHarness.screen != nil { UITestHarness.note("GIF maker on screen (\(photos.count) pictures to pick from)") }
            #endif
        }
        .onDisappear { task?.cancel() }
    }

    private func toggle(_ id: UUID) {
        if let index = selected.firstIndex(of: id) {
            selected.remove(at: index)
        } else if selected.count < 20 {
            selected.append(id)
        }
    }

    private func url(_ name: String) -> URL { Storage.imagesDirectory.appending(path: name) }

    private func make() {
        status = nil
        let words = CaptionOverlay.verbatim(caption)
        if ImagePrompt.mentionsMinor(words) {
            status = "She can't make that. Everyone has to be an adult."
            return
        }
        let jobID = UUID()
        let cancelled = StopFlag()
        let finished = StopFlag()
        JobCenter.shared.track(jobID, kind: .gif, title: mode == .library ? "GIF from your photos" : "GIF variations",
                               cancel: { cancelled.value = true; task?.cancel() })
        task = Task { await JobCenter.$current.withValue(jobID) {
            defer {
                working = nil
                if !cancelled.value {
                    JobCenter.shared.finish(jobID, finished.value ? .done : (Task.isCancelled ? .cancelled : .failed),
                                            reason: finished.value ? nil : (status ?? "Stopped."))
                }
            }
            var frames: [CGImage] = []
            var request = ""
            switch mode {
            case .library:
                working = "Putting the frames together…"
                for id in selected {
                    guard let photo = photos.first(where: { $0.id == id }),
                          let name = photo.plainFileName ?? photo.fileName,
                          let data = try? Data(contentsOf: url(name)),
                          let image = GIFTools.frames(data, maxSide: 1024)?.images.first else { continue }
                    frames.append(image)
                }
            case .variations:
                guard let photo = photos.first(where: { $0.id == base }), let seed = photo.seed else { return }
                request = photo.request
                let lines = changes
                for index in 0..<frameCount {
                    if Task.isCancelled { return }
                    working = "Frame \(index + 1) of \(frameCount)…"
                    let change = lines.isEmpty ? "" : lines[index % lines.count]
                    let description = change.isEmpty ? photo.request : photo.request + ", " + change
                    do {
                        let (image, _) = try await chat.studioPicture(scene: description, request: description,
                                                                      seed: UInt32(truncatingIfNeeded: seed), context: context, modelStore: modelStore)
                        frames.append(image)
                    } catch {
                        status = "Frame \(index + 1) didn't come out: \(error.localizedDescription)"
                        return
                    }
                }
            }
            guard frames.count >= 2, !Task.isCancelled else {
                if frames.count < 2 { status = "At least two frames are needed." }
                return
            }
            working = "Writing the GIF…"
            let gifFrames = GIFTools.Frames(images: GIFTools.fitted(frames), delays: Array(repeating: delay, count: frames.count), loops: loops)
            let delayValue = delay, loopsValue = loops, position = position, style = style, placement = placement, band = band
            let result: (plain: Data, captioned: Data?)? = await Task.detached(priority: .userInitiated) {
                guard let plain = GIFTools.encode(gifFrames) else { return nil }
                let captioned = words.isEmpty ? nil : GIFTools.captioned(plain, text: words, position: position, style: style,
                                                                          placement: placement, band: band)
                return (plain, captioned)
            }.value
            guard let result, let plainName = try? GIFTools.write(result.plain) else {
                status = "The GIF couldn't be written."
                return
            }
            let made = CaptionedPhoto(request: request, caption: words, position: position)
            made.style = style
            made.placement = placement
            made.band = band
            made.imported = true
            made.isAnimated = true
            made.frameDelay = delayValue
            made.loops = loopsValue
            made.plainFileName = plainName
            made.fileName = result.captioned.flatMap { try? GIFTools.write($0) }
            context.insert(made)
            try? context.save()
            finished.value = true
            onMade(made)
        } }
    }
}

/// Studio > Captioned photos > GIF from a link: he pastes or types a link (or pastes a GIF itself),
/// and it's downloaded only when he taps Download. It must really be an image; it's kept in Hope's
/// protected library with the link as a note, plays animated, and can be captioned.
struct GIFFromLinkView: View {
    var onSaved: (CaptionedPhoto) -> Void

    @Environment(\.modelContext) private var context
    @State private var link = ""
    @State private var downloading = false
    @State private var status: String?
    @State private var pending: (data: Data, kind: ImageImport.Kind, source: String?)?
    @State private var confirmAdult = false
    /// A Reddit gallery: he picks which item.
    @State private var choices: [RedditLink.Media] = []
    @State private var choosing = false

    var body: some View {
        Form {
            Section {
                TextField("https://…", text: $link, axis: .vertical)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack(spacing: 16) {
                    Button("Paste", systemImage: "doc.on.clipboard") { paste() }
                    Spacer()
                    Button(downloading ? "Downloading…" : "Download") { download() }
                        .disabled(downloading || ImageImport.link(link) == nil)
                }
                .buttonStyle(.borderless)
                if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text("Nothing is fetched until you tap Download, and only from this link. Use the direct link to a GIF or image file, or a Reddit post (its GIF or video becomes a GIF, up to \(Int(VideoGIFLimits.maxSeconds)) seconds). It's kept inside Hope only, never saved to Photos or shared.")
            }
        }
        .navigationTitle("GIF from a link")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $choosing) {
            NavigationStack {
                List(choices) { item in
                    Button {
                        choosing = false
                        fetch(item)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(item.label)
                            Text([item.kind.rawValue.uppercased(), item.width > 0 ? "\(item.width) x \(item.height)" : nil].compactMap { $0 }.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle("Which one?")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Add this to your library?", isPresented: $confirmAdult, titleVisibility: .visible) {
            Button("Yes, anyone in it is an adult (18+)") { save() }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text("Only images where everyone is an adult.")
        }
    }

    private func paste() {
        let board = UIPasteboard.general
        if let gif = board.data(forPasteboardType: UTType.gif.identifier), ImageImport.kind(gif) == .gif {
            pending = (gif, .gif, nil)
            confirmAdult = true
        } else if let url = board.url {
            link = url.absoluteString
        } else if let text = board.string {
            link = text
        } else if let image = board.image, let png = image.pngData() {
            pending = (png, .png, nil)
            confirmAdult = true
        } else {
            status = "There's no link or GIF on the clipboard."
        }
    }

    private func download() {
        downloading = true
        status = nil
        let text = link
        if let url = ImageImport.link(text), RedditLink.target(url) != nil {
            // A Reddit post: read its public JSON on the phone, find the GIF or video in it.
            status = "Reading the post…"
            Task {
                do {
                    let found = try await LinkImageDownload.redditMedia(url)
                    if found.count > 1, found.contains(where: { $0.label.hasPrefix("Item") }) {
                        downloading = false
                        status = nil
                        choices = found
                        choosing = true
                    } else if let first = found.first {
                        fetch(first)
                    }
                } catch {
                    downloading = false
                    status = error.localizedDescription
                }
            }
            return
        }
        Task {
            defer { downloading = false }
            do {
                let result = try await LinkImageDownload.fetch(text)
                pending = (result.data, result.kind, result.url.absoluteString)
                confirmAdult = true
            } catch {
                status = error.localizedDescription
            }
        }
    }

    /// One Reddit item: a GIF or image as it is, a video made into a GIF on the phone.
    private func fetch(_ item: RedditLink.Media) {
        downloading = true
        status = item.kind == .video ? "Downloading the video…" : "Downloading…"
        Task {
            defer { downloading = false }
            do {
                let got = try await LinkImageDownload.download(item)
                if let file = got.videoFile {
                    defer { try? FileManager.default.removeItem(at: file) }
                    status = "Making the GIF…"
                    let gif = try await Task.detached(priority: .userInitiated) { try await VideoGIF.make(from: file) }.value
                    pending = (gif, .gif, link)
                } else if let data = got.data, let kind = ImageImport.kind(data) {
                    pending = (data, kind, link)
                } else {
                    throw LinkImageDownload.Failure.notImage
                }
                status = nil
                confirmAdult = true
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func save() {
        guard let pending else { return }
        self.pending = nil
        let photo = CaptionedPhoto(request: "", caption: "", position: .bottom)
        photo.imported = true
        photo.sourceURL = pending.source
        do {
            if pending.kind == .gif, GIFTools.frameCount(pending.data) > 1 {
                photo.isAnimated = true
                photo.plainFileName = try GIFTools.write(pending.data)
            } else {
                photo.plainFileName = try ChatController.importStudioPhoto(pending.data)
            }
        } catch {
            status = "That image couldn't be read."
            return
        }
        context.insert(photo)
        try? context.save()
        status = "Saved to your GIF library."
        onSaved(photo)
    }
}

/// One group of the GIF maker's settings: a small header, the controls on a card, a footnote.
private struct GIFBlock<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.footnote).foregroundStyle(.secondary).textCase(.uppercase)
            }
            VStack(alignment: .leading, spacing: 12) { content }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.11), in: .rect(cornerRadius: 12))
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

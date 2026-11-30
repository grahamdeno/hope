import SwiftUI
import SwiftData
import UIKit
import HopeCore

/// The comics she and he make together. Kept inside Hope only; there is no export.
struct ComicsListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Comic.createdAt, order: .reverse) private var comics: [Comic]
    @State private var creating = false
    @State private var opened: Comic?
    @State private var reading: Comic?

    var body: some View {
        List {
            if comics.isEmpty {
                ContentUnavailableView("No comics yet", systemImage: "rectangle.split.2x2",
                                       description: Text("Start one with a premise; she drafts the script, then draws the panels."))
            }
            ForEach(comics) { comic in
                let readable = comic.pages.contains { page in page.panels.contains { $0.fileName != nil } }
                HStack(spacing: 12) {
                    Button {
                        if readable { reading = comic } else { opened = comic }
                    } label: {
                        HStack(spacing: 12) {
                            StudioThumb(fileName: comic.fileNames.first).frame(width: 56)
                            VStack(alignment: .leading) {
                                Text(comic.title.isEmpty ? "Untitled" : comic.title).font(.headline)
                                Text("\(comic.pages.count) page\(comic.pages.count == 1 ? "" : "s")" + (readable ? " · Tap to read" : " · Not drawn yet"))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Button { opened = comic } label: {
                        Image(systemName: "pencil").padding(8)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Edit")
                }
                .contextMenu {
                    if readable { Button("Read", systemImage: "book") { reading = comic } }
                    Button("Edit", systemImage: "pencil") { opened = comic }
                }
            }
            .onDelete { offsets in
                for index in offsets { delete(comics[index]) }
            }
        }
        .navigationTitle("Comics")
        .navigationDestination(for: Comic.self) { ComicEditor(comic: $0) }
        .navigationDestination(item: $opened) { ComicEditor(comic: $0) }
        .fullScreenCover(item: $reading) { comic in
            ComicReader(pages: comic.pages, title: comic.title) { reading = nil }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { creating = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New comic")
            }
        }
        .sheet(isPresented: $creating) {
            NewComicSheet { comic in
                creating = false
                opened = comic
            }
        }
    }

    private func delete(_ comic: Comic) {
        for name in comic.fileNames {
            try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name))
        }
        context.delete(comic)
        try? context.save()
    }
}

/// Title, premise, cast and page layouts for a new comic.
struct NewComicSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let onCreate: (Comic) -> Void

    @State private var title = ""
    @State private var premise = ""
    @State private var others: [Comics.Character] = []
    @State private var layouts: [Comics.Layout] = [.four]
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Comic") {
                    TextField("Title", text: $title)
                    TextField("Premise: what happens", text: $premise, axis: .vertical).lineLimit(2...6)
                }
                CastSection(others: $others)
                Section {
                    ForEach(layouts.indices, id: \.self) { i in
                        Picker("Page \(i + 1)", selection: $layouts[i]) {
                            ForEach(Comics.Layout.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                    .onDelete { layouts.remove(atOffsets: $0) }
                    if layouts.count < Comics.maxPages {
                        Button("Add a page") { layouts.append(.four) }
                    }
                } header: {
                    Text("Pages")
                }
                if let problem {
                    Text(problem).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("New comic")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }
                        .disabled(premise.trimmingCharacters(in: .whitespaces).isEmpty || layouts.isEmpty)
                }
            }
        }
    }

    private func create() {
        let texts = [title, premise] + others.flatMap { [$0.name, $0.look] }
        guard !Comics.mentionsMinor(texts) else {
            problem = "Everyone in a comic has to be an adult."
            return
        }
        let comic = Comic(title: title, premise: premise)
        comic.others = others
        comic.pages = layouts.map { Comics.Page(layout: $0) }
        context.insert(comic)
        try? context.save()
        onCreate(comic)
    }
}

/// Other cast members besides her. Each is described as an adult.
struct CastSection: View {
    @Binding var others: [Comics.Character]

    var body: some View {
        Section {
            ForEach($others) { $person in
                VStack(alignment: .leading) {
                    TextField("Name", text: $person.name)
                    TextField("Look: hair, build, clothes (an adult)", text: $person.look, axis: .vertical)
                        .font(.footnote)
                }
            }
            .onDelete { others.remove(atOffsets: $0) }
            Button("Add someone") { others.append(Comics.Character(name: "", look: "")) }
        } header: {
            Text("Cast")
        } footer: {
            Text("She's always in it. Everyone is an adult over 18.")
        }
    }
}

/// Edit a comic: the script panel by panel, drawing each panel, and reading it.
struct ComicEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    @Query private var relationships: [Relationship]

    let comic: Comic
    @State private var title = ""
    @State private var premise = ""
    @State private var others: [Comics.Character] = []
    @State private var pages: [Comics.Page] = []
    @State private var loaded = false
    @State private var working: String?
    @State private var drawing: UUID?
    @State private var status: String?
    @State private var reading = false
    @State private var stopRequested = false

    private var busy: Bool { working != nil || chat.isBusy }

    var body: some View {
        Form {
            Section("Comic") {
                TextField("Title", text: $title)
                TextField("Premise", text: $premise, axis: .vertical).lineLimit(2...6)
            }
            CastSection(others: $others)
            Section {
                Button("Write the script with her") { writeScript() }
                    .disabled(busy || premise.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Draw all missing panels") { drawAll() }
                    .disabled(busy || modelStore.imageState != .ready)
                Button("Read") { reading = true }
                    .disabled(pages.isEmpty)
                if let working {
                    HStack {
                        ProgressView()
                        Text(working).font(.footnote)
                        Spacer()
                        Button("Stop") { stopRequested = true }.font(.footnote)
                    }
                }
                if let status {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Made on this phone and kept inside Hope, with no export. Everyone in it is an adult.")
            }
            ForEach($pages) { $page in
                Section {
                    Picker("Layout", selection: $page.layout) {
                        ForEach(Comics.Layout.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .onChange(of: page.layout) { page.fitPanels() }
                    ForEach($page.panels) { $panel in
                        PanelEditor(panel: $panel,
                                    number: (page.panels.firstIndex(where: { $0.id == panel.id }) ?? 0) + 1,
                                    progress: drawing == panel.id ? (chat.studioProgress ?? 0) : nil,
                                    canDraw: !busy && modelStore.imageState == .ready) { regenerate in
                            draw(panelID: panel.id, newSeed: regenerate)
                        }
                    }
                } header: {
                    HStack {
                        Text("Page \((pages.firstIndex(where: { $0.id == page.id }) ?? 0) + 1)")
                        Spacer()
                        Button("Remove", role: .destructive) { removePage(page.id) }
                            .font(.caption)
                            .disabled(busy || pages.count == 1)
                    }
                }
            }
            if pages.count < Comics.maxPages {
                Section {
                    Button("Add a page") { pages.append(Comics.Page(layout: .four)) }
                }
            }
        }
        .navigationTitle(title.isEmpty ? "Comic" : title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .onChange(of: title) { save() }
        .onChange(of: premise) { save() }
        .onChange(of: others) { save() }
        .onChange(of: pages) { save() }
        .fullScreenCover(isPresented: $reading) {
            ComicReader(pages: pages, title: title) { reading = false }
        }
    }

    private var herName: String { relationships.first?.profile.herName ?? "" }

    private func load() {
        guard !loaded else { return }
        loaded = true
        title = comic.title
        premise = comic.premise
        others = comic.others
        pages = comic.pages
    }

    private func save() {
        guard loaded else { return }
        comic.title = title
        comic.premise = premise
        comic.others = others
        comic.pages = pages
        try? context.save()
    }

    private func removePage(_ id: UUID) {
        guard let index = pages.firstIndex(where: { $0.id == id }) else { return }
        for name in pages[index].panels.compactMap(\.fileName) {
            try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name))
        }
        pages.remove(at: index)
    }

    /// She drafts the script one page at a time; each page knows what happened before it.
    private func writeScript() {
        let texts = [title, premise] + others.flatMap { [$0.name, $0.look] }
        guard !Comics.mentionsMinor(texts) else {
            status = "Everyone in a comic has to be an adult."
            return
        }
        stopRequested = false
        status = nil
        Task {
            defer { working = nil }
            var story = ""
            for index in pages.indices {
                if stopRequested { break }
                working = "Writing page \(index + 1) of \(pages.count)…"
                let instruction = Comics.scriptInstruction(
                    premise: premise, herName: herName, others: others, page: index + 1, pageCount: pages.count,
                    panelCount: pages[index].layout.panelCount, story: story
                )
                do {
                    let text = try await chat.studioText(instruction: instruction, maxTokens: 480, context: context,
                                                         modelStore: modelStore, settings: settings)
                    var written = Comics.parseScript(text)
                    if written.isEmpty {
                        status = "She didn't write page \(index + 1) in panels. Try again."
                        continue
                    }
                    for i in written.indices where Comics.mentionsMinor(written[i]) {
                        written[i] = Comics.Panel()
                        written[i].note = "That panel was left out: everyone has to be an adult."
                    }
                    var page = pages[index]
                    for i in page.panels.indices where i < written.count {
                        // Keep a drawn picture only if the scene didn't change.
                        let old = page.panels[i]
                        var new = written[i]
                        new.id = old.id
                        if old.scene == new.scene { new.fileName = old.fileName; new.seed = old.seed } else if let name = old.fileName {
                            try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name))
                        }
                        page.panels[i] = new
                    }
                    pages[index] = page
                    story = [story, Comics.storyLine(written)].filter { !$0.isEmpty }.joined(separator: "; ")
                    if story.count > 600 { story = String(story.suffix(600)) }
                } catch {
                    status = error.localizedDescription
                    break
                }
            }
        }
    }

    private func drawAll() {
        stopRequested = false
        status = nil
        let missing = pages.flatMap(\.panels).filter { $0.fileName == nil && !$0.scene.isEmpty }.map(\.id)
        guard !missing.isEmpty else {
            status = "Every panel with a scene is drawn."
            return
        }
        Task {
            defer { working = nil }
            for (n, id) in missing.enumerated() {
                if stopRequested { break }
                working = "Drawing panel \(n + 1) of \(missing.count)…"
                await drawPanel(id, newSeed: false)
            }
        }
    }

    private func draw(panelID: UUID, newSeed: Bool) {
        status = nil
        Task {
            working = "Drawing…"
            defer { working = nil }
            await drawPanel(panelID, newSeed: newSeed)
        }
    }

    private func locate(_ id: UUID) -> (Int, Int)? {
        for p in pages.indices {
            if let i = pages[p].panels.firstIndex(where: { $0.id == id }) { return (p, i) }
        }
        return nil
    }

    /// One panel: the chat model is out of memory before Stable Diffusion loads (makePicture does
    /// that); her look references and seed keep her consistent from panel to panel.
    private func drawPanel(_ id: UUID, newSeed: Bool) async {
        guard let (p, i) = locate(id) else { return }
        let panel = pages[p].panels[i]
        guard !Comics.mentionsMinor(panel), !Comics.mentionsMinor(others.flatMap { [$0.name, $0.look] }) else {
            pages[p].panels[i].note = "That panel can't be drawn: everyone has to be an adult."
            return
        }
        drawing = id
        defer { drawing = nil }
        let seed: UInt32? = newSeed ? UInt32.random(in: 1...UInt32.max) : panel.seed.map { UInt32(truncatingIfNeeded: $0) }
        do {
            let (image, used) = try await chat.studioPicture(
                scene: Comics.panelScene(panel, others: others), request: panel.framing.keywords,
                seed: seed, context: context, modelStore: modelStore
            )
            guard let data = UIImage(cgImage: image).pngData() else { throw ImageEngine.ImageError.noImage }
            let name = "comic-\(UUID().uuidString).png"
            let url = Storage.imagesDirectory.appending(path: name)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            Storage.protect(url)
            guard let (p2, i2) = locate(id) else { try? FileManager.default.removeItem(at: url); return }
            if let old = pages[p2].panels[i2].fileName {
                try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: old))
            }
            pages[p2].panels[i2].fileName = name
            pages[p2].panels[i2].seed = Int(used)
            pages[p2].panels[i2].note = nil
        } catch {
            if let (p2, i2) = locate(id) { pages[p2].panels[i2].note = error.localizedDescription }
        }
    }
}

/// One panel's script, editable, with its picture.
struct PanelEditor: View {
    @Binding var panel: Comics.Panel
    let number: Int
    let progress: Double?
    let canDraw: Bool
    let onDraw: (_ regenerate: Bool) -> Void

    var body: some View {
        DisclosureGroup {
            TextField("Scene: what the camera sees", text: $panel.scene, axis: .vertical).lineLimit(2...5)
            Picker("Framing", selection: $panel.framing) {
                ForEach(ImagePrompt.Framing.choices, id: \.self) { Text($0.label).tag($0) }
            }
            TextField("Speaker", text: $panel.speaker)
            TextField("Dialogue", text: $panel.dialogue, axis: .vertical).lineLimit(1...3)
            TextField("Caption (narration)", text: $panel.caption, axis: .vertical).lineLimit(1...3)
            Button(panel.fileName == nil ? "Draw this panel" : "Regenerate this panel") { onDraw(panel.fileName != nil) }
                .disabled(!canDraw || panel.scene.trimmingCharacters(in: .whitespaces).isEmpty)
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    StudioThumb(fileName: panel.fileName).frame(width: 48)
                    if let progress { ProgressRing(fraction: progress).frame(width: 28, height: 28) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Panel \(number)").font(.subheadline.bold())
                    Text(panel.note ?? (panel.scene.isEmpty ? "No scene yet" : panel.scene))
                        .font(.caption)
                        .foregroundStyle(panel.note == nil ? Color.secondary : Color.orange)
                        .lineLimit(2)
                }
            }
        }
    }
}

/// A page as drawn: panels in their grid with black borders, narration boxes and speech bubbles on top.
struct ComicPageView: View {
    let page: Comics.Page

    var body: some View {
        GeometryReader { geo in
            let frames = page.layout.frames()
            ZStack(alignment: .topLeading) {
                Color.white
                ForEach(Array(zip(page.panels.indices, frames)), id: \.0) { index, frame in
                    let rect = CGRect(x: frame.x * geo.size.width, y: frame.y * geo.size.height,
                                      width: frame.width * geo.size.width, height: frame.height * geo.size.height)
                    PanelView(panel: page.panels[index], scale: geo.size.width / 400)
                        .frame(width: rect.width, height: rect.height)
                        .clipped()
                        .overlay(Rectangle().stroke(Color.black, lineWidth: max(2, geo.size.width / 160)))
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
        }
        .aspectRatio(Comics.pageAspect, contentMode: .fit)
    }
}

struct PanelView: View {
    let panel: Comics.Panel
    let scale: CGFloat

    var body: some View {
        ZStack {
            Color(white: 0.9)
            if let name = panel.fileName,
               let image = UIImage(contentsOfFile: Storage.imagesDirectory.appending(path: name).path) {
                Image(uiImage: image).resizable().scaledToFill()
            }
        }
        .overlay(alignment: .topLeading) {
            if !panel.caption.isEmpty {
                Text(panel.caption)
                    .font(.system(size: 11 * scale, weight: .semibold, design: .serif))
                    .foregroundStyle(.black)
                    .padding(5 * scale)
                    .background(Color(red: 1, green: 0.93, blue: 0.6))
                    .border(Color.black, width: max(1, scale))
                    .padding(4 * scale)
            }
        }
        .overlay(alignment: .bottom) {
            if !panel.dialogue.isEmpty {
                SpeechBubble(text: panel.dialogue, scale: scale)
                    .padding(.horizontal, 8 * scale)
                    .padding(.bottom, 8 * scale)
            }
        }
    }
}

struct SpeechBubble: View {
    let text: String
    let scale: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: 12 * scale, weight: .bold, design: .rounded))
            .foregroundStyle(.black)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10 * scale)
            .padding(.vertical, 6 * scale)
            .background(BubbleShape(tail: 8 * scale).fill(.white))
            .overlay(BubbleShape(tail: 8 * scale).stroke(.black, lineWidth: max(1, 1.4 * scale)))
            .padding(.top, 8 * scale)
    }
}

/// A rounded bubble with a small tail at the top pointing up at the speaker.
struct BubbleShape: Shape {
    let tail: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: min(rect.height / 2, 14))
        let x = rect.midX - rect.width * 0.15
        path.move(to: CGPoint(x: x - tail, y: rect.minY + 0.5))
        path.addLine(to: CGPoint(x: x - tail * 0.4, y: rect.minY - tail))
        path.addLine(to: CGPoint(x: x + tail * 0.6, y: rect.minY + 0.5))
        return path
    }
}

/// Swipe through the pages; tap a page to open it full screen and zoom.
/// Reads a comic full screen: swipe page to page, pinch or double-tap to zoom into the panels.
/// Pages are drawn into images for the reader only; nothing is saved or shared.
struct ComicReader: View {
    let pages: [Comics.Page]
    var title: String = ""
    let onClose: () -> Void
    @State private var selection = 0
    @State private var rendered: [UUID: UIImage] = [:]
    @State private var showChrome = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $selection) {
                ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                    Group {
                        if let image = rendered[page.id] {
                            ZoomableImage(image: image) { withAnimation { showChrome.toggle() } }
                        } else {
                            ProgressView().tint(.white)
                        }
                    }
                    .tag(index)
                    .onAppear { renderAround(index) }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
        }
        .overlay(alignment: .top) {
            if showChrome {
                HStack {
                    Text(title.isEmpty ? "Comic" : title).font(.headline).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(.white)
                            .padding(12).background(.white.opacity(0.15), in: .circle)
                    }
                    .accessibilityLabel("Close")
                }
                .padding()
                .background(LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if showChrome, !pages.isEmpty {
                Text("Page \(selection + 1) of \(pages.count)")
                    .font(.footnote.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.white.opacity(0.15), in: .capsule)
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!showChrome)
        .onAppear { renderAround(0) }
    }

    /// Draws this page and its neighbors, and lets go of pages far away.
    private func renderAround(_ index: Int) {
        let keep = Set((index - 1...index + 1).filter { pages.indices.contains($0) }.map { pages[$0].id })
        for id in rendered.keys where !keep.contains(id) { rendered[id] = nil }
        for i in index - 1...index + 1 where pages.indices.contains(i) && rendered[pages[i].id] == nil {
            if let image = render(pages[i]) { rendered[pages[i].id] = image }
        }
    }

    /// The page as one image, only for this in-app reader (never saved or shared).
    @MainActor private func render(_ page: Comics.Page) -> UIImage? {
        let renderer = ImageRenderer(content: ComicPageView(page: page).frame(width: 1080, height: 1620))
        renderer.scale = 2
        return renderer.uiImage
    }
}

/// Pinch and double-tap zoom with panning, like Photos. A single tap toggles the reader's controls.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    var onTap: () -> Void = {}

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .black
        scroll.contentInsetAdjustmentBehavior = .never
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        view.isUserInteractionEnabled = true
        scroll.addSubview(view)
        context.coordinator.imageView = view
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap))
        single.require(toFail: double)
        scroll.addGestureRecognizer(single)
        scroll.isAccessibilityElement = true
        scroll.accessibilityLabel = "Comic page"
        scroll.accessibilityHint = "Pinch or double-tap to zoom"
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.onTap = onTap
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
            scroll.zoomScale = 1
        }
        DispatchQueue.main.async { context.coordinator.layout(scroll) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        var onTap: () -> Void
        private var laidOutSize: CGSize = .zero
        init(onTap: @escaping () -> Void) { self.onTap = onTap }

        func layout(_ scroll: UIScrollView) {
            guard let imageView, scroll.bounds.size != .zero, scroll.zoomScale == 1, laidOutSize != scroll.bounds.size else { return }
            laidOutSize = scroll.bounds.size
            imageView.frame = CGRect(origin: .zero, size: scroll.bounds.size)
            scroll.contentSize = scroll.bounds.size
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scroll: UIScrollView) {
            // Keeps the page centered while it's smaller than the screen.
            guard let imageView else { return }
            let x = max(0, (scroll.bounds.width - imageView.frame.width) / 2)
            let y = max(0, (scroll.bounds.height - imageView.frame.height) / 2)
            scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }

        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView, let imageView else { return }
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let size = CGSize(width: scroll.bounds.width / 2.5, height: scroll.bounds.height / 2.5)
                scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }

        @objc func singleTap() { onTap() }
    }
}

struct ZoomedPage: Identifiable {
    let image: UIImage
    let id = UUID()
    init(_ image: UIImage) { self.image = image }
}

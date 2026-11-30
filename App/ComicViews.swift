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

    var body: some View {
        List {
            if comics.isEmpty {
                ContentUnavailableView("No comics yet", systemImage: "rectangle.split.2x2",
                                       description: Text("Start one with a premise; she drafts the script, then draws the panels."))
            }
            ForEach(comics) { comic in
                NavigationLink(value: comic) {
                    HStack(spacing: 12) {
                        StudioThumb(fileName: comic.fileNames.first).frame(width: 56)
                        VStack(alignment: .leading) {
                            Text(comic.title.isEmpty ? "Untitled" : comic.title).font(.headline)
                            Text("\(comic.pages.count) page\(comic.pages.count == 1 ? "" : "s")")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .onDelete { offsets in
                for index in offsets { delete(comics[index]) }
            }
        }
        .navigationTitle("Comics")
        .navigationDestination(for: Comic.self) { ComicEditor(comic: $0) }
        .navigationDestination(item: $opened) { ComicEditor(comic: $0) }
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
            ComicReader(pages: pages) { reading = false }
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
                ForEach(ImagePrompt.Framing.allCases, id: \.self) { Text($0.label).tag($0) }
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
struct ComicReader: View {
    let pages: [Comics.Page]
    let onClose: () -> Void
    @State private var selection = 0
    @State private var zoomed: ZoomedPage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $selection) {
                ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                    ComicPageView(page: page)
                        .padding(8)
                        .tag(index)
                        .onTapGesture { zoomed = render(page).map(ZoomedPage.init) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Opens the page full screen")
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
        }
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(.white)
                    .padding(12).background(.white.opacity(0.15), in: .circle)
            }
            .accessibilityLabel("Close")
            .padding()
        }
        .fullScreenCover(item: $zoomed) { item in
            ImageViewer(image: item.image, onKeepLook: nil) { zoomed = nil }
        }
    }

    /// The page as one image, only for the in-app full-screen viewer (never saved or shared).
    @MainActor private func render(_ page: Comics.Page) -> UIImage? {
        let renderer = ImageRenderer(content: ComicPageView(page: page).frame(width: 1080, height: 1620))
        renderer.scale = 1
        return renderer.uiImage
    }
}

struct ZoomedPage: Identifiable {
    let image: UIImage
    let id = UUID()
    init(_ image: UIImage) { self.image = image }
}

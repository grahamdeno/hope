import SwiftUI
import SwiftData
import UIKit
import ImageIO
import HopeCore

/// The comics she and he make together. Kept inside Hope only; there is no export.
struct ComicsListView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    @Query(sort: \Comic.createdAt, order: .reverse) private var comics: [Comic]
    @State private var creating = false
    @State private var opened: Comic?
    @State private var reading: Comic?

    private var listed: [Comic] {
        comics.sorted { a, b in
            if a.isNew != b.isNew { return a.isNew }
            return a.createdAt > b.createdAt
        }
    }

    @State private var filter: ComicFilter = .all
    @State private var pendingDelete: Comic?
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var confirmDeleteMany = false

    /// The bottom bar's filter.
    enum ComicFilter: String, CaseIterable, Identifiable {
        case all = "All", hearted = "Hearted", drawn = "Ready to read", unfinished = "Not drawn yet"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .all: "rectangle.split.2x2"
            case .hearted: "heart"
            case .drawn: "book"
            case .unfinished: "pencil"
            }
        }
    }

    private static let tall = Array(repeating: GridItem(.flexible(), spacing: GridLayout.gap), count: 3)

    private func readable(_ comic: Comic) -> Bool {
        comic.isImported || comic.pages.contains { page in page.panels.contains { $0.fileName != nil } }
    }

    private var shown: [Comic] {
        listed.filter { comic in
            switch filter {
            case .all: true
            case .hearted: comic.hearted
            case .drawn: readable(comic)
            case .unfinished: !readable(comic)
            }
        }
    }

    /// Why a comic needs him, if it does: a stopped job, unwritten pages, or why tonight's didn't finish.
    private func trouble(_ comic: Comic) -> String? {
        if let problem = ComicJobs.shared.problems[comic.id] { return problem }
        let unwritten = Comics.unwrittenPages(comic.pages)
        if !unwritten.isEmpty {
            return "Page\(unwritten.count == 1 ? "" : "s") \(unwritten.map { String($0 + 1) }.joined(separator: ", ")) not written yet"
        }
        return nightlyReason(comic)
    }

    var body: some View {
        ScrollView {
            if comics.isEmpty {
                ContentUnavailableView("No comics yet", systemImage: "rectangle.split.2x2",
                                       description: Text("Start one with a premise; she drafts the script, then draws the panels."))
                    .padding(.top, 60)
            } else if shown.isEmpty {
                ContentUnavailableView("Nothing here", systemImage: filter.symbol,
                                       description: Text("No comics match \(filter.rawValue)."))
                    .padding(.top, 60)
            }
            LazyVGrid(columns: Self.tall, spacing: GridLayout.gap) {
                ForEach(shown) { comic in
                    let canRead = readable(comic)
                    let picked = selecting && selected.contains(comic.id)
                    Button {
                        if selecting {
                            if selected.contains(comic.id) { selected.remove(comic.id) } else { selected.insert(comic.id) }
                        } else {
                            open(comic, read: canRead)
                        }
                    } label: {
                        ComicTile(comic: comic, progress: ComicJobs.shared.progress[comic.id]?.fraction,
                                  needsHim: trouble(comic) != nil)
                            .overlay(alignment: .topTrailing) { if selecting { TilePickMark(picked: picked) } }
                            .overlay { if picked { Color.white.opacity(0.18).allowsHitTesting(false) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(picked ? .isSelected : [])
                    .accessibilityLabel((comic.title.isEmpty ? "Untitled" : comic.title) + (selecting ? "" : canRead ? ", tap to read" : ", not drawn yet"))
                    .contextMenu {
                        if let job = ComicJobs.shared.progress[comic.id] {
                            Text(job.phase)
                        } else if let trouble = trouble(comic) {
                            Text(trouble)
                        }
                        if canRead { Button("Read", systemImage: "book") { open(comic, read: true) } }
                        if !comic.isImported { Button("Edit", systemImage: "pencil") { open(comic, read: false) } }
                        Button(comic.hearted ? "Remove heart" : "Heart", systemImage: comic.hearted ? "heart.slash" : "heart") {
                            comic.hearted.toggle()
                            try? context.save()
                        }
                        if canFinish(comic) { Button("Finish now", systemImage: "play.fill") { finish(comic) } }
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = comic }
                    }
                }
            }
            .padding(.bottom, 90)
        }
        .modifier(GridScrollEdge())
        .confirmationDialog(ComicActions.confirmTitle(1), isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let comic = pendingDelete { ComicActions.delete([comic], context: context) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(ComicActions.note)
        }
        .confirmationDialog(ComicActions.confirmTitle(selected.count), isPresented: $confirmDeleteMany, titleVisibility: .visible) {
            Button(selected.count == 1 ? "Delete" : "Delete \(selected.count) comics", role: .destructive) {
                ComicActions.delete(comics.filter { selected.contains($0.id) }, context: context)
                selected = []
                selecting = false
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ComicActions.note)
        }
        .navigationTitle("Comics")
        .navigationDestination(for: Comic.self) { ComicEditor(comic: $0) }
        .navigationDestination(item: $opened) { ComicEditor(comic: $0) }
        .fullScreenCover(item: $reading) { comic in
            ComicReader(pages: comic.pages, title: comic.title, cover: comic.coverFileName, images: comic.importedPages,
                        hearted: comic.hearted,
                        onHeart: { comic.hearted.toggle(); try? context.save() },
                        onHeartPanel: { ComicJobs.shared.toggleHeart(comic, panelID: $0, context: context) },
                        onDelete: {
                            reading = nil
                            ComicActions.deleteAfterClose(comic, context: context)
                        },
                        onClose: { reading = nil })
        }
        .toolbar {
            if !comics.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button(selecting ? "Cancel" : "Select") {
                        selecting.toggle()
                        if !selecting { selected = [] }
                    }
                }
            }
            if !selecting {
                ToolbarItem(placement: .primaryAction) {
                    Button { creating = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New comic")
                }
            }
        }
        .onChange(of: filter) { selected = selected.intersection(shown.map(\.id)) }
        .sheet(isPresented: $creating) {
            NewComicSheet { comic in
                creating = false
                opened = comic
            }
        }
        .safeAreaInset(edge: .bottom) {
          if selecting {
            ComicSelectionBar(count: selected.count, total: shown.count,
                              onToggleAll: {
                                  if selected.count == shown.count { selected = [] } else { selected = Set(shown.map(\.id)) }
                              },
                              onDelete: { confirmDeleteMany = true })
          } else {
          VStack(spacing: 4) {
            if TonightComics.count > 0 {
                Text("\(TonightComics.count) comic\(TonightComics.count == 1 ? "" : "s") waiting for Night mode tonight.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 6)
            } else if NightlyComicStore.settings.enabled {
                Text("Nightly comic is on. Leave the phone plugged in overnight.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 6)
            }
            if !comics.isEmpty {
                GridCountBar(text: "\(shown.count.formatted()) Comic\(shown.count == 1 ? "" : "s")", filtered: filter != .all) {
                    Picker("Show", selection: $filter) {
                        ForEach(ComicFilter.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
                    }
                }
            }
          }
          }
        }
    }

    private func open(_ comic: Comic, read: Bool) {
        if comic.isNew {
            comic.isNew = false
            try? context.save()
        }
        if read { reading = comic } else { opened = comic }
    }

    private func canFinish(_ comic: Comic) -> Bool {
        guard comic.isNightly, !ComicJobs.shared.isRunning(comic) else { return false }
        return comic.pages.isEmpty || ComicNext.action(pages: comic.pages, coverDrawn: comic.coverFileName != nil) != .nothing
    }

    private func nightlyReason(_ comic: Comic) -> String? {
        let state = NightlyComicStore.state
        guard comic.isNightly, state.currentComicID == comic.id, let reason = state.unfinishedReason,
              !ComicJobs.shared.isRunning(comic) else { return nil }
        return NightlyComic.unfinishedReasonLabel(reason)
    }

    private func finish(_ comic: Comic) {
        NightlyComicScheduler.shared.finishNow(comic: comic, chat: chat, context: context, modelStore: modelStore, settings: settings)
    }

}

/// Deleting comics, from Comics, the bookshelf or the reader: the job stops, everything waiting for it
/// (Draw tonight, a background run, a redrawn panel) is dropped, every picture file goes (cover, panels,
/// imported pages), it leaves his shelves, then the comic itself. No undo.
/// Select's bottom bar for comics (Comics and the bookshelf): Select all / none, the count, and the trash.
struct ComicSelectionBar: View {
    let count: Int
    let total: Int
    var noun = "comic"
    let onToggleAll: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack {
            Button(count == total && total > 0 ? "Select none" : "Select all", action: onToggleAll)
            Spacer()
            Text("\(count) selected").font(.footnote).foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
            .disabled(count == 0)
            .accessibilityLabel("Delete the picked \(noun)s")
        }
        .font(.footnote.bold())
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .background(.bar)
    }
}

@MainActor
enum ComicActions {
    static func delete(_ comics: [Comic], context: ModelContext) {
        for comic in comics {
            ComicJobs.shared.forget(comic)
            TonightComics.remove(comic.id)
            ShelfStore.shared.forget(comic.id)
            for name in Set(comic.fileNames) {
                try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name))
            }
            context.delete(comic)
        }
        try? context.save()
    }

    /// From the reader: the cover closes first, then the comic goes, so nothing on screen still reads it.
    static func deleteAfterClose(_ comic: Comic, context: ModelContext) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            delete([comic], context: context)
        }
    }

    static func confirmTitle(_ count: Int) -> String {
        count == 1 ? "Delete this comic?" : "Delete \(count) comics?"
    }

    static let note = "Its pages and pictures are deleted from Hope. This can't be undone."
}

/// A comic as a tall 2:3 tile: its cover (or first drawn panel), the title along the bottom, New and heart
/// marks, a thin progress line while it's being made, and an orange mark when it needs him.
private struct ComicTile: View {
    let comic: Comic
    let progress: Double?
    let needsHim: Bool
    @State private var image: UIImage?

    private var fileName: String? { comic.coverFileName ?? comic.fileNames.first }

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "rectangle.split.2x2").font(.title).foregroundStyle(.secondary)
                }
            }
            .clipped()
            .overlay(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(comic.title.isEmpty ? "Untitled" : comic.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    if let progress {
                        ProgressView(value: progress).tint(.pink)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 3) {
                    if comic.isNew { TileBadge(text: "New") }
                    if needsHim { TileBadge(symbol: "exclamationmark.triangle.fill", tint: .orange) }
                }
                .padding(4)
            }
            .overlay(alignment: .topTrailing) {
                if comic.hearted { TileBadge(symbol: "heart.fill", tint: .pink).padding(4) }
            }
            .contentShape(Rectangle())
            .task(id: fileName) {
                guard let fileName else { image = nil; return }
                image = await StudioThumbCache.thumbnail(fileName)
            }
    }
}

/// Title, premise, cast and page layouts for a new comic.
struct NewComicSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    @Query private var relationships: [Relationship]
    let onCreate: (Comic) -> Void

    enum Mode: String, CaseIterable { case prompt = "One prompt", manual = "Step by step" }
    @State private var mode: Mode = .prompt
    @State private var story = ""
    @State private var pageCount = Comics.defaultPageCount
    /// Draw tonight (the default): saved now, written and drawn in Night mode on the charger.
    @AppStorage("comicDrawTonight") private var drawTonight = true

    @State private var title = ""
    @State private var premise = ""
    @State private var others: [Comics.Character] = []
    @State private var layouts: [Comics.Layout] = [.four]
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("How", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                if mode == .prompt {
                    Section {
                        TextField("The story, in a sentence or two", text: $story, axis: .vertical).lineLimit(3...8)
                        Stepper("Pages: \(pageCount)", value: $pageCount, in: 1...Comics.maxPages)
                    } footer: {
                        Text("She plans it (title, cast with fixed looks, pages), writes every panel, then draws the cover and all panels in the comic look, in the background. You can redo any panel or change its words after.")
                    }
                    Section {
                        Picker("When", selection: $drawTonight) {
                            Text("Draw tonight").tag(true)
                            Text("Now").tag(false)
                        }
                        .pickerStyle(.segmented)
                    } footer: {
                        Text(drawTonight
                             ? "Saved now; nothing runs during the day. Start Night mode tonight with the phone on the charger (Jobs > Night mode) and she writes and draws it there."
                             : "Starts now: about \(Comics.estimateMinutes(pages: pageCount)) minutes of drawing, and the phone gets warm. Leaving Hope pauses it until you're back.")
                    }
                    if let problem {
                        Text(problem).foregroundStyle(.red).font(.footnote)
                    }
                } else {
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
            }
            .navigationTitle("New comic")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode == .prompt ? "Make it" : "Create") { mode == .prompt ? createFromPrompt() : create() }
                        .disabled(mode == .prompt ? story.trimmingCharacters(in: .whitespaces).isEmpty
                                  : (premise.trimmingCharacters(in: .whitespaces).isEmpty || layouts.isEmpty))
                }
            }
        }
    }

    private func createFromPrompt() {
        let clean = story.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Comics.mentionsMinor([clean]) else {
            problem = "Everyone in a comic has to be an adult."
            return
        }
        let comic = Comic(title: "", premise: clean)
        comic.storyPrompt = clean
        context.insert(comic)
        try? context.save()
        if drawTonight {
            TonightComics.add(comic.id, pageCount: pageCount)
            dismiss()
            return
        }
        ComicJobs.shared.makeFromPrompt(comic, prompt: clean, pageCount: pageCount,
                                        herName: relationships.first?.profile.herName ?? "",
                                        chat: chat, context: context, modelStore: modelStore, settings: settings)
        onCreate(comic)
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
                    // Stated, so the pictures never draw a man as a woman (or the other way round).
                    Picker("Drawn as", selection: Binding(get: { person.gender ?? Comics.inferGender(person.look) },
                                                          set: { $person.wrappedValue.gender = $0 })) {
                        Text("Man").tag(DirectorRow.Gender.man)
                        Text("Woman").tag(DirectorRow.Gender.woman)
                    }
                    .pickerStyle(.segmented)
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

    private var job: ComicJobs.Progress? { ComicJobs.shared.progress[comic.id] }
    /// Re-checked every few seconds so a stalled job frees the buttons without anything else changing.
    @State private var clock = Date()
    @State private var viewingPanel: PanelRef?
    private var jobRunning: Bool { ComicJobs.shared.isRunning(comic) }
    private var busy: Bool { working != nil || chat.isBusy || jobRunning }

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
                if let problem = ComicJobs.shared.problems[comic.id] {
                    Text(problem).font(.footnote).foregroundStyle(.orange)
                    if let need = ComicJobs.shared.needs[comic.id] {
                        Button(need == .chatModel ? "Download her chat model" : "Download the picture model") {
                            if need == .chatModel { modelStore.retry() } else { modelStore.retryImage() }
                        }
                    }
                }
                if clock > .distantPast, ComicJobs.shared.isStalled(comic) {
                    Text("This comic stopped making progress. Tap Write the missing pages or Draw to start it again.")
                        .font(.footnote).foregroundStyle(.orange)
                } else if chat.isBusy, !jobRunning, working == nil {
                    Text("She's busy in the chat right now; the comic buttons come back when she's done.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !Comics.unwrittenPages(pages).isEmpty {
                    Button("Write the missing pages") {
                        save()
                        status = nil
                        ComicJobs.shared.writeMissing(comic, herName: herName, chat: chat, context: context,
                                                      modelStore: modelStore, settings: settings)
                    }
                    .disabled(busy)
                    .foregroundStyle(.orange)
                }
                Button("Draw the cover and all missing panels") { drawAll() }
                    .disabled(busy)
                Button(comic.coverFileName == nil ? "Draw the cover" : "Redraw the cover") {
                    ComicJobs.shared.redrawCover(comic, chat: chat, context: context, modelStore: modelStore)
                }
                .disabled(busy || modelStore.imageState != .ready)
                Button("Read") { reading = true }
                    .disabled(pages.isEmpty)
                if let job {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(job.phase).font(.footnote)
                            Spacer()
                            Button("Stop") { ComicJobs.shared.stop(comic) }.font(.footnote)
                        }
                        ProgressView(value: job.fraction).tint(.pink)
                        if chat.studioProgress != nil, let page = job.page {
                            ProgressView(value: chat.studioProgress ?? 0) {
                                Text((page == 0 ? "Cover" : "Page \(page)") + (chat.pictureStatus.map { " · " + $0 } ?? ""))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            .tint(.secondary)
                        }
                    }
                }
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
                Text("Made on this phone and kept inside Hope, with no export. Everyone in it is an adult. Drawn in the comic look (the illustrated model when it's on the phone).")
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
                                    progress: ComicJobs.shared.drawingPanel == panel.id ? (chat.studioProgress ?? 0) : nil,
                                    canDraw: !busy && modelStore.imageState == .ready,
                                    onView: { save(); viewingPanel = PanelRef(id: panel.id) }) { regenerate in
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
        .onChange(of: ComicJobs.shared.revision[comic.id]) { reloadFromComic() }
        .fullScreenCover(item: $viewingPanel) { ref in PanelViewer(comic: comic, startID: ref.id) }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                clock = Date()
            }
        }
        .fullScreenCover(isPresented: $reading) {
            ComicReader(pages: pages, title: title, cover: comic.coverFileName) { reading = false }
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

    /// The background job changed the saved comic: show it (his own edits are paused while it runs).
    private func reloadFromComic() {
        loaded = false
        title = comic.title
        premise = comic.premise
        others = comic.others
        pages = comic.pages
        DispatchQueue.main.async { loaded = true }
    }

    private func save() {
        guard loaded, !jobRunning else { return }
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
                    panelCount: pages[index].layout.panelCount, story: story,
                    storyline: comic.storyline.map { Comics.parseSavedStoryline($0, pageCount: pages.count) }
                )
                do /* every page is tried; failures are shown on the panels */ {
                    // Every panel gets its text: placed by number, asked for again if left out.
                    let panelCount = pages[index].layout.panelCount
                    let result = await Comics.writePage(panelCount: panelCount, isCancelled: { Task.isCancelled }) { missing in
                        let ask = missing.map { Comics.missingPanelsInstruction(instruction, missing: $0) } ?? instruction
                        return try await chat.studioText(instruction: ask, maxTokens: Comics.scriptTokens(panelCount: panelCount),
                                                         context: context, modelStore: modelStore, settings: settings)
                    }
                    var written = result.panels
                    for i in result.missing where i < written.count { written[i].note = Comics.unwrittenNote(result.error) }
                    if !result.missing.isEmpty {
                        let left = result.missing.map { String($0 + 1) }.joined(separator: ", ")
                        status = "Page \(index + 1): panel\(result.missing.count == 1 ? "" : "s") \(left) couldn't be written"
                            + (result.error.map { " (\($0))" } ?? "") + ". Tap “Write the missing pages” to try again."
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
                }
            }
        }
    }

    private func drawAll() {
        save()
        status = nil
        ComicJobs.shared.drawAll(comic, chat: chat, context: context, modelStore: modelStore)
    }

    private func draw(panelID: UUID, newSeed: Bool) {
        save()
        status = nil
        ComicJobs.shared.drawPanel(comic, panelID: panelID, newSeed: newSeed, chat: chat, context: context, modelStore: modelStore)
    }
}

/// One panel's script, editable, with its picture.
struct PanelEditor: View {
    @Binding var panel: Comics.Panel
    let number: Int
    let progress: Double?
    let canDraw: Bool
    var onView: (() -> Void)? = nil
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
            if panel.fileName != nil, let onView {
                Button("View full screen (heart, retry, change)") { onView() }
            }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    StudioThumb(fileName: panel.fileName).frame(width: 48)
                    if let progress { ProgressRing(fraction: progress).frame(width: 28, height: 28) }
                    if panel.isHearted {
                        Image(systemName: "heart.fill").font(.caption2).foregroundStyle(.pink)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                }
                .frame(width: 48)
                .contentShape(.rect)
                .highPriorityGesture(TapGesture().onEnded { if panel.fileName != nil { onView?() } })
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

/// A page as drawn: panels in their grid with black borders; each panel's words sit in bands outside its art.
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
                ComicPageBorder(width: geo.size.width)
            }
        }
        .aspectRatio(Comics.pageAspect, contentMode: .fit)
    }
}

/// One panel. His rule (t133u): words never cover the art. Narration sits in a band above the
/// picture and dialogue in a band below it, each sized to its words; the art takes what's left
/// (CaptionLayout.panel, tested so the bands never overlap the art).
struct PanelView: View {
    let panel: Comics.Panel
    let scale: CGFloat

    var body: some View {
        GeometryReader { geo in
            let slots = Self.slots(panel, size: geo.size, scale: scale)
            let textScale = CGFloat(slots.textScale)
            VStack(spacing: 0) {
                if let band = slots.caption {
                    Text(panel.caption)
                        .font(.system(size: Self.captionFont(scale) * textScale, weight: .semibold, design: .serif))
                        .foregroundStyle(.black)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Self.captionPad(scale))
                        .frame(width: band.width, height: band.height)
                        .background(Color(red: 1, green: 0.93, blue: 0.6))
                        .overlay(alignment: .bottom) { Rectangle().fill(.black).frame(height: max(1, scale)) }
                }
                ZStack {
                    Color(white: 0.9)
                    if let name = panel.fileName,
                       let image = UIImage(contentsOfFile: Storage.imagesDirectory.appending(path: name).path) {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .frame(width: slots.art.width, height: slots.art.height)
                .clipped()
                if let band = slots.dialogue {
                    SpeechBubble(text: panel.dialogue, scale: scale * textScale)
                        .minimumScaleFactor(0.5)
                        .padding(.horizontal, Self.bubbleInset(scale))
                        .frame(width: band.width, height: band.height)
                        .background(Color.white)
                        .overlay(alignment: .top) { Rectangle().fill(.black).frame(height: max(1, scale)) }
                }
            }
        }
    }

    static func captionFont(_ scale: CGFloat) -> CGFloat { 11 * scale }
    static func captionPad(_ scale: CGFloat) -> CGFloat { 5 * scale }
    static func bubbleInset(_ scale: CGFloat) -> CGFloat { 8 * scale }

    /// The bands' heights come from the words wrapped at the panel's width.
    static func slots(_ panel: Comics.Panel, size: CGSize, scale: CGFloat) -> CaptionLayout.PanelSlots {
        let caption = panel.caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let dialogue = panel.dialogue.trimmingCharacters(in: .whitespacesAndNewlines)
        var captionHeight = 0.0, dialogueHeight = 0.0
        if !caption.isEmpty {
            let font = UIFont.systemFont(ofSize: captionFont(scale), weight: .semibold)
            let serif = font.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: captionFont(scale)) } ?? font
            captionHeight = Double(textHeight(caption, font: serif, width: size.width - captionPad(scale) * 2) + captionPad(scale) * 2)
        }
        if !dialogue.isEmpty {
            let font = UIFont.systemFont(ofSize: 12 * scale, weight: .bold)
            let rounded = font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 12 * scale) } ?? font
            let width = size.width - bubbleInset(scale) * 2 - 20 * scale
            // Text, the bubble's padding, its tail and the space above and below it.
            dialogueHeight = Double(textHeight(dialogue, font: rounded, width: width) + 12 * scale + 8 * scale + 8 * scale)
        }
        return CaptionLayout.panel(in: CGRect(origin: .zero, size: size), captionHeight: captionHeight, dialogueHeight: dialogueHeight)
    }

    private static func textHeight(_ text: String, font: UIFont, width: CGFloat) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: font])
            .boundingRect(with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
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
    /// The cover picture; with one, the cover (title lettering over it) is the first page.
    var cover: String? = nil
    /// A comic from a web gallery: its page pictures, shown as they are, one per page (then `pages` is empty).
    var images: [String] = []
    var hearted: Bool = false
    var onHeart: (() -> Void)? = nil
    /// Long-press a page to heart one of its panels.
    var onHeartPanel: ((UUID) -> Void)? = nil
    /// Set where the comic can be deleted from the reader (it asks first, then the reader closes).
    var onDelete: (() -> Void)? = nil
    let onClose: () -> Void
    @State private var confirmDelete = false
    @State private var heartedPanels: Set<UUID> = []
    @State private var selection = 0
    /// The page on screen is zoomed in: it pans, and the strip doesn't page.
    @State private var zoomed = false
    @State private var isHearted = false
    @State private var rendered: [UUID: UIImage] = [:]
    @State private var showChrome = true
    private static let coverID = UUID()

    private var sheetIDs: [UUID] {
        if !images.isEmpty { return images.indices.map(Self.imageID) }
        return (cover == nil ? [] : [Self.coverID]) + pages.map(\.id)
    }

    private var pageCount: Int { images.isEmpty ? pages.count : images.count }

    /// A fixed id for picture page `index` of an imported comic.
    private static func imageID(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012x", index)) ?? UUID()
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // Swipe up for the next page, down for the one before (his request), one page at a time.
            // At 1x the page takes no drag, so the strip pages; zoomed in, it pans and the strip holds still.
            ScrollView(.vertical) {
              LazyVStack(spacing: 0) {
                ForEach(Array(sheetIDs.enumerated()), id: \.element) { index, id in
                    Group {
                        if let image = rendered[id] {
                            ZoomableImage(image: image, onTap: { withAnimation { showChrome.toggle() } },
                                          onZoomed: { if index == selection { zoomed = $0 } },
                                          resetZoom: index != selection)
                        } else {
                            ProgressView().tint(.white)
                        }
                    }
                    .containerRelativeFrame([.horizontal, .vertical])
                    .id(index)
                    .onAppear { renderAround(index) }
                    .contextMenu {
                        if let onHeartPanel, let page = pages.first(where: { $0.id == id }) {
                            ForEach(Array(page.panels.enumerated()).filter { $0.element.fileName != nil }, id: \.element.id) { n, panel in
                                let on = heartedPanels.contains(panel.id)
                                Button(on ? "Remove heart from panel \(n + 1)" : "Heart panel \(n + 1)", systemImage: on ? "heart.slash" : "heart") {
                                    if on { heartedPanels.remove(panel.id) } else { heartedPanels.insert(panel.id) }
                                    onHeartPanel(panel.id)
                                }
                            }
                        }
                    }
                }
              }
              .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: Binding<Int?>(get: { selection }, set: { if let page = $0 { selection = page } }))
            .scrollIndicators(.hidden)
            .scrollDisabled(zoomed)
            .ignoresSafeArea()
        }
        .onChange(of: selection) { _, page in
            zoomed = false
            renderAround(page)
        }
        .overlay(alignment: .top) {
            if showChrome {
                HStack {
                    Text(title.isEmpty ? "Comic" : title).font(.headline).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    if onHeart != nil {
                        Button(action: { isHearted.toggle(); onHeart?() }) {
                            Image(systemName: isHearted ? "heart.fill" : "heart").font(.body.weight(.semibold))
                                .foregroundStyle(isHearted ? .pink : .white)
                                .padding(12).background(.white.opacity(0.15), in: .circle)
                        }
                        .accessibilityLabel(isHearted ? "Remove heart" : "Heart")
                    }
                    if onDelete != nil {
                        Button { confirmDelete = true } label: {
                            Image(systemName: "trash").font(.body.weight(.semibold)).foregroundStyle(.white)
                                .padding(12).background(.white.opacity(0.15), in: .circle)
                        }
                        .accessibilityLabel("Delete comic")
                    }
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
            if showChrome, pageCount > 0 {
                Text(images.isEmpty && cover != nil && selection == 0 ? "Cover"
                     : "Page \(selection + (cover == nil || !images.isEmpty ? 1 : 0)) of \(pageCount)")
                    .font(.footnote.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.white.opacity(0.15), in: .capsule)
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!showChrome)
        .confirmationDialog(ComicActions.confirmTitle(1), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { onDelete?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ComicActions.note)
        }
        .onAppear {
            isHearted = hearted
            heartedPanels = Set(pages.flatMap(\.panels).filter(\.isHearted).map(\.id))
            renderAround(0)
        }
    }

    /// Draws this page and its neighbors, and lets go of pages far away.
    private func renderAround(_ index: Int) {
        let ids = sheetIDs
        let keep = Set((index - 1...index + 1).filter { ids.indices.contains($0) }.map { ids[$0] })
        for id in rendered.keys where !keep.contains(id) { rendered[id] = nil }
        for i in index - 1...index + 1 where ids.indices.contains(i) && rendered[ids[i]] == nil {
            if let image = render(ids[i]) { rendered[ids[i]] = image }
        }
    }

    /// The page as one image, only for this in-app reader (never saved or shared). Pages are
    /// 1414 x 2000 in proportion.
    @MainActor private func render(_ id: UUID) -> UIImage? {
        if !images.isEmpty {
            guard let index = images.indices.first(where: { Self.imageID($0) == id }) else { return nil }
            return ImportedComicPage.load(images[index])
        }
        let size = CGSize(width: 1080, height: 1080 / Comics.pageAspect)
        let content: AnyView
        if id == Self.coverID, let cover {
            content = AnyView(ComicCoverView(title: title, fileName: cover).frame(width: size.width, height: size.height))
        } else if let page = pages.first(where: { $0.id == id }) {
            content = AnyView(ComicPageView(page: page).frame(width: size.width, height: size.height))
        } else {
            return nil
        }
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        return renderer.uiImage
    }
}

/// Pinch and double-tap zoom with panning, like Photos. A single tap toggles the reader's controls.
/// At 1x the scroll view does not take a sideways drag, so a gallery pager can turn the page.
/// While zoomed it pans, and a clearly downward drag at 1x can close the page.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    var onTap: () -> Void = {}
    var onZoomed: (Bool) -> Void = { _ in }
    /// When set, a downward drag at 1x closes. Comics leave these nil and keep their own paging.
    var onDismissChanged: ((CGFloat) -> Void)? = nil
    var onDismissEnded: ((CGFloat, CGFloat) -> Void)? = nil
    /// False when this page is not the one on screen: the zoom goes back to fitted.
    var resetZoom: Bool = false
    /// A one-finger slide sideways zooms continuously, right in and left out (Found, his request).
    /// Only where sideways drags turn no pages.
    var slideZoom: Bool = false

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = LayoutReportingScrollView()
        // Fits the picture whenever the view gets its real size. Laying out only from
        // updateUIView missed the first page of a pager opened full screen: its size was still
        // zero (or mid-presentation) then, and nothing asked again, so the picture stayed at its
        // natural size, zoomed in and pinned to the top left.
        scroll.onLayout = { [weak coordinator = context.coordinator] scroll in coordinator?.layout(scroll) }
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.isScrollEnabled = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .black
        scroll.contentInsetAdjustmentBehavior = .never
        let view = UIImageView(image: image)
        // Not the image's natural size: layout() fits it to the screen as soon as there is one.
        view.frame = .zero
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
        let dismiss = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.dismissPan(_:)))
        dismiss.delegate = context.coordinator
        context.coordinator.dismissPan = dismiss
        scroll.addGestureRecognizer(dismiss)
        let slide = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.slidePan(_:)))
        slide.maximumNumberOfTouches = 1
        slide.delegate = context.coordinator
        context.coordinator.slidePan = slide
        scroll.addGestureRecognizer(slide)
        scroll.isAccessibilityElement = true
        scroll.accessibilityLabel = "Photo"
        scroll.accessibilityHint = "Pinch or double-tap to zoom. Swipe sideways for the next one."
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onZoomed = onZoomed
        context.coordinator.onDismissChanged = onDismissChanged
        context.coordinator.onDismissEnded = onDismissEnded
        context.coordinator.slideZoom = slideZoom
        if slideZoom { scroll.accessibilityHint = "Pinch, double-tap or slide sideways to zoom." }
        if resetZoom, scroll.zoomScale > 1.01 {
            scroll.setZoomScale(1, animated: false)
            scroll.isScrollEnabled = false
            onZoomed(false)
        }
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
            scroll.zoomScale = 1
            scroll.isScrollEnabled = false
        }
        DispatchQueue.main.async { context.coordinator.layout(scroll) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        weak var imageView: UIImageView?
        weak var dismissPan: UIPanGestureRecognizer?
        weak var slidePan: UIPanGestureRecognizer?
        var slideZoom = false
        /// The current sideways slide: the zoom follows the finger (`VideoZoom.Slide` gives the scale).
        private var slide: VideoZoom.Slide?
        /// Where the slide first touched, on the screen (scroll view frame coordinates).
        private var slideAnchor: CGPoint = .zero
        var onTap: () -> Void
        var onZoomed: (Bool) -> Void = { _ in }
        var onDismissChanged: ((CGFloat) -> Void)?
        var onDismissEnded: ((CGFloat, CGFloat) -> Void)?
        init(onTap: @escaping () -> Void) { self.onTap = onTap }

        /// At 1x the picture always fills the view exactly, fitted. This checks the picture's actual
        /// frame, the content size, inset and offset on every layout rather than remembering the last
        /// size, so a stale value from an earlier, mid-presentation size can't leave it zoomed or offset.
        func layout(_ scroll: UIScrollView) {
            let size = scroll.bounds.size
            guard let imageView, size.width > 0, size.height > 0, !scroll.isZooming, !scroll.isZoomBouncing,
                  abs(scroll.zoomScale - 1) < 0.001 else { return }
            let fitted = CGRect(origin: .zero, size: size)
            if imageView.frame != fitted || scroll.contentSize != size {
                imageView.frame = fitted
                scroll.contentSize = size
            }
            if scroll.contentInset != .zero { scroll.contentInset = .zero }
            if scroll.contentOffset != .zero { scroll.contentOffset = .zero }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scroll: UIScrollView) {
            // Panning belongs to this view only while zoomed. At 1x the gallery pager takes a sideways drag.
            scroll.isScrollEnabled = scroll.zoomScale > 1.01
            onZoomed(scroll.zoomScale > 1.01)
            // Keeps the page centered while it's smaller than the screen.
            guard let imageView else { return }
            let x = max(0, (scroll.bounds.width - imageView.frame.width) / 2)
            let y = max(0, (scroll.bounds.height - imageView.frame.height) / 2)
            scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            if let pan = gesture as? UIPanGestureRecognizer, pan === slidePan {
                guard slideZoom else { return false }
                let t = pan.translation(in: pan.view)
                return VideoZoom.slideZoomStarts(dx: Double(t.x), dy: Double(t.y))
            }
            guard let pan = gesture as? UIPanGestureRecognizer, pan === dismissPan,
                  onDismissChanged != nil || onDismissEnded != nil else { return false }
            let scroll = pan.view as? UIScrollView
            if (scroll?.zoomScale ?? 1) > 1.01 { return false }
            let t = pan.translation(in: pan.view)
            if MediaStrip.turnsPage(dx: Double(t.x), dy: Double(t.y), zoomed: false, minimum: 8) { return false }
            return t.y > abs(t.x) && t.y > 8
        }

        /// The pager's scroll, and this view's own panning while zoomed, wait until a slide has
        /// been ruled out: a sideways slide zooms; anything else goes on as before.
        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            gesture === slidePan && slideZoom && other is UIPanGestureRecognizer && other.view is UIScrollView
        }

        /// Sideways slide zoom on the spot first touched, straight from the finger (no animation),
        /// carrying on from the current zoom. Kept between 1x and the scroll view's maximum.
        @objc func slidePan(_ gesture: UIPanGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView else { return }
            let finger = gesture.location(in: scroll)
            switch gesture.state {
            case .began:
                let t = gesture.translation(in: scroll)
                slideAnchor = CGPoint(x: finger.x - t.x - scroll.contentOffset.x, y: finger.y - t.y - scroll.contentOffset.y)
                slide = VideoZoom.Slide(base: VideoZoom.Transform(scale: Double(scroll.zoomScale), offset: .zero),
                                        anchor: .zero, position: Double(finger.x - scroll.contentOffset.x))
            case .changed:
                guard var current = slide else { return }
                // Only the scale is used; the scroll view keeps the touched spot still below.
                let size = VideoZoom.Size(width: Double(scroll.bounds.width), height: Double(scroll.bounds.height))
                _ = current.move(to: Double(finger.x - scroll.contentOffset.x), viewport: size)
                slide = current
                let scale = min(scroll.maximumZoomScale, max(scroll.minimumZoomScale, CGFloat(current.scale)))
                zoom(scroll, to: scale, keeping: slideAnchor)
            case .ended, .cancelled, .failed:
                slide = nil
                if scroll.zoomScale <= 1.01 { scroll.setZoomScale(1, animated: true) }
            default:
                break
            }
        }

        /// Sets the zoom so the content under `anchor` (a point on the screen) stays under it.
        private func zoom(_ scroll: UIScrollView, to scale: CGFloat, keeping anchor: CGPoint) {
            let old = scroll.zoomScale
            guard old > 0, scale != old else { return }
            let content = CGPoint(x: (anchor.x + scroll.contentOffset.x) / old, y: (anchor.y + scroll.contentOffset.y) / old)
            scroll.setZoomScale(scale, animated: false)
            let inset = scroll.contentInset
            let maxX = max(-inset.left, scroll.contentSize.width - scroll.bounds.width + inset.right)
            let maxY = max(-inset.top, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
            let x = min(maxX, max(-inset.left, content.x * scale - anchor.x))
            let y = min(maxY, max(-inset.top, content.y * scale - anchor.y))
            scroll.contentOffset = CGPoint(x: x, y: y)
        }

        @objc func dismissPan(_ gesture: UIPanGestureRecognizer) {
            let t = gesture.translation(in: gesture.view)
            switch gesture.state {
            case .changed:
                onDismissChanged?(max(0, t.y))
            case .ended, .cancelled, .failed:
                let v = gesture.velocity(in: gesture.view)
                onDismissEnded?(max(0, t.y), t.y + v.y * 0.25)
            default:
                break
            }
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

/// A scroll view that tells ZoomableImage each time UIKit lays it out, so the picture is fitted
/// once the view has its final size, not only when SwiftUI happens to update it.
final class LayoutReportingScrollView: UIScrollView {
    var onLayout: ((UIScrollView) -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(self)
    }
}

struct ZoomedPage: Identifiable {
    let image: UIImage
    let id = UUID()
    init(_ image: UIImage) { self.image = image }
}

/// The decorative page frame: a thin double rule in the page margin.
struct ComicPageBorder: View {
    let width: CGFloat
    var body: some View {
        let inset = width * 0.007
        ZStack {
            Rectangle().stroke(Color.black, lineWidth: max(1.5, width / 260)).padding(inset)
            Rectangle().stroke(Color(red: 0.85, green: 0.35, blue: 0.45), lineWidth: max(1, width / 400)).padding(inset * 2.2)
        }
        .allowsHitTesting(false)
    }
}

/// The cover: bold stylized title lettering in a band at the top, the cover picture below it, page border.
struct ComicCoverView: View {
    let title: String
    let fileName: String

    /// The title sits in its own band above the cover art, never over it (t133u).
    var body: some View {
        GeometryReader { geo in
            let band = min(geo.size.height * 0.3, Self.titleHeight(title, width: geo.size.width))
            VStack(spacing: 0) {
                Text(title.isEmpty ? "Untitled" : title.uppercased())
                    .font(.system(size: geo.size.width / 9, weight: .black, design: .rounded))
                    .italic()
                    .foregroundStyle(LinearGradient(colors: [Color(red: 1, green: 0.85, blue: 0.3), Color(red: 1, green: 0.45, blue: 0.5)],
                                                    startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black, radius: 0, x: geo.size.width / 160, y: geo.size.width / 160)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.4)
                    .lineLimit(3)
                    .padding(.horizontal, geo.size.width * 0.06)
                    .frame(width: geo.size.width, height: band)
                    .background(Color.black)
                ZStack {
                    Color.black
                    if let image = UIImage(contentsOfFile: Storage.imagesDirectory.appending(path: fileName).path) {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height - band)
                .clipped()
            }
            .overlay(alignment: .topLeading) { ComicPageBorder(width: geo.size.width) }
        }
        .aspectRatio(Comics.pageAspect, contentMode: .fit)
    }

    static func titleHeight(_ title: String, width: CGFloat) -> CGFloat {
        let size = width / 9
        let font = UIFont.systemFont(ofSize: size, weight: .black)
        let text = (title.isEmpty ? "Untitled" : title.uppercased()) as NSString
        let h = text.boundingRect(with: CGSize(width: width * 0.88, height: .greatestFiniteMagnitude),
                                  options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil).height
        return ceil(h + width * 0.08)
    }
}

struct PanelRef: Identifiable { let id: UUID }

/// One comic panel full screen (his request): zoom, swipe between the drawn panels, Heart, Retry
/// (new seed, same prompt) and Change (his words lead the prompt). The new picture is shown with
/// Keep new / Keep old; the panel keeps its old picture until he picks.
struct PanelViewer: View {
    let comic: Comic
    let startID: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @State private var selection: UUID?
    @State private var changing = false
    @State private var editText = ""

    private struct Item: Identifiable { let page: Int; let index: Int; let panel: Comics.Panel; var id: UUID { panel.id } }

    private var items: [Item] {
        comic.pages.enumerated().flatMap { p, page in
            page.panels.enumerated().compactMap { i, panel in panel.fileName == nil ? nil : Item(page: p, index: i, panel: panel) }
        }
    }
    private var current: Item? { items.first { $0.id == (selection ?? startID) } ?? items.first }
    private var jobs: ComicJobs { ComicJobs.shared }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $selection) {
                ForEach(items) { item in
                    let name = jobs.candidates[item.id]?.fileName ?? item.panel.fileName
                    Group {
                        if let name, let image = UIImage(contentsOfFile: Storage.imagesDirectory.appending(path: name).path) {
                            ZoomableImage(image: image)
                        } else {
                            ProgressView().tint(.white)
                        }
                    }
                    .tag(Optional(item.id))
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
        }
        .overlay(alignment: .top) { topBar }
        .overlay(alignment: .bottom) { bottomBar }
        .onAppear { selection = startID }
        .alert("Change this panel", isPresented: $changing) {
            TextField("For example: make it night", text: $editText)
            Button("Draw it") { if let current { preview(current, edit: editText) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your words lead the picture. The panel keeps its picture until you keep the new one.")
        }
    }

    private var topBar: some View {
        HStack {
            if let current {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Page \(current.page + 1) · Panel \(current.index + 1)").font(.headline).foregroundStyle(.white)
                    if let place = items.firstIndex(where: { $0.id == current.id }) {
                        Text(MediaStrip.label(index: place, count: items.count)).font(.caption).foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
            Spacer()
            if let current {
                Button { jobs.toggleHeart(comic, panelID: current.id, context: context) } label: {
                    Image(systemName: current.panel.isHearted ? "heart.fill" : "heart").font(.body.weight(.semibold))
                        .foregroundStyle(current.panel.isHearted ? .pink : .white)
                        .padding(12).background(.white.opacity(0.15), in: .circle)
                }
                .accessibilityLabel(current.panel.isHearted ? "Remove heart" : "Heart")
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(.white)
                    .padding(12).background(.white.opacity(0.15), in: .circle)
            }
            .accessibilityLabel("Close")
        }
        .padding()
        .background(LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder private var bottomBar: some View {
        if let current {
            VStack(spacing: 10) {
                if jobs.drawingPanel == current.id {
                    ProgressView(value: chat.studioProgress ?? 0).tint(.pink)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(chat.pictureStatus ?? jobs.progress[comic.id]?.phase ?? "Starting…").font(.footnote).foregroundStyle(.white)
                    }
                    Button("Stop") { jobs.stop(comic) }.buttonStyle(.bordered).tint(.white)
                } else if let candidate = jobs.candidates[current.id] {
                    Text(candidate.edit.isEmpty ? "New picture" : "New picture: \(candidate.edit)").font(.footnote).foregroundStyle(.white)
                    HStack(spacing: 12) {
                        Button("Keep new") { jobs.keepCandidate(comic, panelID: current.id, context: context) }.buttonStyle(.borderedProminent).tint(.pink)
                        Button("Keep old") { jobs.discardCandidate(panelID: current.id) }.buttonStyle(.bordered).tint(.white)
                    }
                } else {
                    HStack(spacing: 12) {
                        Button("Retry", systemImage: "arrow.clockwise") { preview(current, edit: "") }.buttonStyle(.bordered).tint(.white)
                        Button("Change", systemImage: "pencil") { editText = ""; changing = true }.buttonStyle(.bordered).tint(.white)
                    }
                    .disabled(jobs.isRunning(comic) || chat.isBusy)
                    if chat.isBusy, !jobs.isRunning(comic), let why = chat.busyReason {
                        Text("She's \(why). Retry and Change work when she's done.").font(.caption).foregroundStyle(.white.opacity(0.8))
                    }
                }
                if let problem = jobs.panelProblems[current.id] ?? jobs.problems[comic.id] {
                    Text(problem).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                }
            }
            .padding()
            .frame(maxWidth: .infinity)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
        }
    }

    private func preview(_ item: Item, edit: String) {
        jobs.previewPanel(comic, panelID: item.id, edit: edit, chat: chat, context: context, modelStore: modelStore)
    }
}

/// A page picture of a comic from a web gallery, read at a size the reader can show (never the full file in memory
/// for a huge picture). Long strips keep more pixels along their length.
enum ImportedComicPage {
    static func load(_ fileName: String) -> UIImage? {
        let url = Storage.imagesDirectory.appending(path: fileName)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var longest = 3000
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > 0 {
            let ratio = Double(max(width, height)) / Double(min(width, height))
            longest = min(max(width, height), ratio > 2.5 ? Int(2000 * ratio) : 3000)
            longest = min(longest, 12_000)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longest,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

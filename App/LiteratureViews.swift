import SwiftUI
import SwiftData
import HopeCore

/// Why a story was not kept. The words stay general: no story text.
enum StoryProblem: LocalizedError {
    case refused
    case unfinished
    case unavailable

    var errorDescription: String? {
        switch self {
        case .refused:
            "She can't write that. Everyone in a story is a fictional adult, and never a real person."
        case .unfinished:
            "She couldn't finish a story. Try again."
        case .unavailable:
            "After Dark is off. Turn it on in her Info page > What she makes."
        }
    }
}

/// Her bookshelf: the After Dark stories she writes and the books he brings in (his own files and Project
/// Gutenberg classics), as a Photos-style grid of tall title covers. They stay in the on-device store.
struct LiteratureLibraryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \LiteratureStory.createdAt, order: .reverse) private var stories: [LiteratureStory]
    @State private var creating = false
    @State private var reading: LiteratureStory?
    @State private var importing = false
    @State private var findingClassic = false
    @State private var pasting = false
    @State private var importNote: String?
    @State private var importBusy = false
    @State private var filter: ShelfFilter
    @State private var pendingDelete: LiteratureStory?
    private let afterDark = FeatureFlags.eroticLiteratureOn

    init(filter: ShelfFilter = .all) {
        _filter = State(initialValue: filter)
    }

    /// The bottom bar's filter.
    enum ShelfFilter: String, CaseIterable, Identifiable {
        case all = "All", reading = "Reading", finished = "Finished", imported = "Imported", gutenberg = "Gutenberg", afterDark = "After Dark"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .all: "books.vertical"
            case .reading: "book"
            case .finished: "checkmark.circle"
            case .imported: "doc"
            case .gutenberg: "building.columns"
            case .afterDark: "moon.stars"
            }
        }
    }

    private static let tall = Array(repeating: GridItem(.flexible(), spacing: GridLayout.gap), count: 3)

    private func includes(_ story: LiteratureStory) -> Bool {
        switch filter {
        case .all: true
        case .reading: BookProgress.state(story) == .reading
        case .finished: BookProgress.state(story) == .finished
        case .imported: ["pdf", "epub", "txt", "pasted"].contains(story.source)
        case .gutenberg: story.source == "gutenberg"
        case .afterDark: story.source.isEmpty
        }
    }

    var body: some View {
        let shown = stories.filter(includes)
        ScrollView {
            if importBusy || importNote != nil {
                VStack(spacing: 6) {
                    if importBusy {
                        HStack(spacing: 10) { ProgressView(); Text("Reading the book…") }
                    }
                    if let importNote { Text(importNote).font(.footnote).foregroundStyle(.secondary) }
                }
                .padding()
            }
            if stories.isEmpty {
                ContentUnavailableView(
                    "Her bookshelf is empty",
                    systemImage: "books.vertical",
                    description: Text("Ask her for an After Dark story, send her a book with + in the chat, or add one here.")
                )
                .padding(.top, 60)
            } else if shown.isEmpty {
                ContentUnavailableView("Nothing here", systemImage: filter.symbol,
                                       description: Text("Nothing on her shelf matches \(filter.rawValue)."))
                    .padding(.top, 60)
            }
            LazyVGrid(columns: Self.tall, spacing: GridLayout.gap) {
                ForEach(shown) { story in
                    Button { reading = story } label: { BookCover(story: story) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Read", systemImage: "book") { reading = story }
                            Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = story }
                        }
                        .accessibilityLabel(BookCover.label(story))
                }
            }
            .padding(.bottom, 70)
        }
        .modifier(GridScrollEdge())
        .navigationTitle(filter == .afterDark ? "After Dark" : "Her bookshelf")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if afterDark {
                        Button("She writes an After Dark story", systemImage: "moon.stars") { creating = true }
                    }
                    Button("Paste a story", systemImage: "doc.on.clipboard") { pasting = true }
                    Button("Import a book (PDF, EPUB, text)", systemImage: "doc.badge.plus") { importing = true }
                    Button("Find a classic (Project Gutenberg)", systemImage: "books.vertical") { findingClassic = true }
                } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !stories.isEmpty {
                GridCountBar(text: "\(shown.count.formatted()) Book\(shown.count == 1 ? "" : "s")", filtered: filter != .all) {
                    Picker("Show", selection: $filter) {
                        ForEach(ShelfFilter.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
                    }
                }
            }
        }
        .confirmationDialog("Take this off her shelf?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let story = pendingDelete {
                    context.delete(story)
                    try? context.save()
                }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("It's deleted from Hope. This can't be undone.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: BookImporter.types) { result in
            guard case .success(let url) = result else { return }
            importBusy = true
            importNote = nil
            Task {
                let outcome = await BookImporter.importFile(url, context: context)
                importBusy = false
                switch outcome {
                case .saved(let story, let leftOut):
                    importNote = leftOut > 0 ? "Added. \(leftOut) passage\(leftOut == 1 ? " was" : "s were") left out under the adult-only rule." : nil
                    reading = story
                case .failed(let message):
                    importNote = message
                }
            }
        }
        .sheet(isPresented: $pasting) {
            PasteStoryView { story, leftOut in
                pasting = false
                importNote = leftOut > 0 ? "Added. \(leftOut) passage\(leftOut == 1 ? " was" : "s were") left out (adult-only rule or Never mention)." : nil
                reading = story
            }
        }
        .sheet(isPresented: $findingClassic) {
            ClassicsSearchView { story in
                findingClassic = false
                reading = story
            }
        }
        .sheet(isPresented: $creating) {
            LiteratureComposeView { story in
                creating = false
                reading = story
            }
        }
        .navigationDestination(item: $reading) { story in
            LiteratureReader(story: story)
        }
    }
}

/// Where he is in a book, for the shelf's Reading and Finished filters. The paragraph count is worked out once
/// per book (by its id and length) and kept in memory, so a long book isn't split on every redraw.
@MainActor
enum BookProgress {
    enum State { case unread, reading, finished }
    private static var paragraphs: [String: Int] = [:]

    static func state(_ story: LiteratureStory) -> State {
        guard story.readParagraph > 2 else { return .unread }
        let key = "\(story.id)-\(story.wordCount)"
        let total = paragraphs[key] ?? {
            let count = StoryLayout.blocks(story.body).count
            paragraphs[key] = count
            return count
        }()
        return story.readParagraph >= max(total - 3, 1) ? .finished : .reading
    }
}

/// A tall 2:3 title cover: a color from the title, the title in a book face, the author, and small marks for
/// After Dark, where it came from, and how far he's read.
struct BookCover: View {
    let story: LiteratureStory

    private var title: String { story.title.isEmpty ? "Untitled" : story.title }
    private var isAfterDark: Bool { story.source.isEmpty }

    private var colors: [Color] {
        if isAfterDark { return [Color(red: 0.16, green: 0.05, blue: 0.14), Color(red: 0.42, green: 0.08, blue: 0.22)] }
        let palette: [(Double, Double, Double)] = [(0.13, 0.25, 0.38), (0.30, 0.18, 0.12), (0.12, 0.30, 0.24),
                                                   (0.32, 0.27, 0.12), (0.22, 0.16, 0.34), (0.35, 0.14, 0.14)]
        let hash = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let (r, g, b) = palette[hash % palette.count]
        return [Color(red: r, green: g, blue: b), Color(red: r * 0.55, green: g * 0.55, blue: b * 0.55)]
    }

    static func label(_ story: LiteratureStory) -> String {
        let kind = story.source.isEmpty ? "After Dark story" : "Book"
        return "\(kind): \(story.title.isEmpty ? "Untitled" : story.title)" + (story.author.isEmpty ? "" : " by \(story.author)")
    }

    var body: some View {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold, design: .serif))
                        .foregroundStyle(.white)
                        .lineLimit(5)
                        .minimumScaleFactor(0.7)
                    if !story.author.isEmpty {
                        Text(story.author)
                            .font(.system(size: 11, design: .serif))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(2)
                    }
                }
                .padding(10)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 3) {
                    if isAfterDark { TileBadge(symbol: "moon.stars.fill") }
                    if story.source == "gutenberg" { TileBadge(symbol: "building.columns.fill") }
                    switch BookProgress.state(story) {
                    case .reading: TileBadge(symbol: "book.fill")
                    case .finished: TileBadge(symbol: "checkmark")
                    case .unread: EmptyView()
                    }
                }
                .padding(5)
            }
            .overlay(alignment: .leading) {
                // A spine shadow, so it reads as a book.
                LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 8)
                    .allowsHitTesting(false)
            }
            .clipped()
            .contentShape(Rectangle())
    }
}

/// He types what the story is about. The chat model writes it on this phone.
struct LiteratureComposeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    var onDone: (LiteratureStory) -> Void

    @State private var request = ""
    @AppStorage("storyTone") private var tone = EroticLiterature.Tone.any.rawValue
    @AppStorage("storyHeat") private var heat = EroticLiterature.Heat.any.rawValue
    @AppStorage("storyVoice") private var voice = EroticLiterature.Voice.any.rawValue
    @State private var job: Task<Void, Never>?
    @State private var error: String?
    private var promptWords: Int { EroticLiterature.promptWords(request) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What the story is about", text: $request, axis: .vertical)
                        .lineLimit(3...12)
                        .disabled(job != nil)
                    HStack {
                        Spacer()
                        Text("\(promptWords)/\(EroticLiterature.promptWordLimit) words")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(promptWords > EroticLiterature.promptWordLimit ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            .accessibilityLabel(promptWords > EroticLiterature.promptWordLimit
                                ? "\(promptWords - EroticLiterature.promptWordLimit) words over; she reads the first \(EroticLiterature.promptWordLimit)"
                                : "\(EroticLiterature.promptWordLimit - promptWords) words left")
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                    StoryPromptGuide()
                    if promptWords > EroticLiterature.promptWordLimit {
                        Text("She reads the first \(EroticLiterature.promptWordLimit) words. Trim the rest or it's left out.")
                            .foregroundStyle(.orange)
                    }
                    Text(voice == EroticLiterature.Voice.guided.rawValue
                         ? "She talks you through it, start to finish, as one flowing story told to you. About an eight-minute read (around 1,750 words), written on this phone, so it takes a little longer to write. She is a fictional adult and never uses your real details. It stays inside Hope. You can close this page; the finished story is saved in the list."
                         : "About a five-minute read (around 1,150 words), written on this phone. Everyone in it is a fictional adult, never a real person. It stays inside Hope. You can close this page; the finished story is saved in the list.")
                    }
                }
                Section {
                    Picker("Tone", selection: $tone) {
                        ForEach(EroticLiterature.Tone.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Picker("Heat", selection: $heat) {
                        ForEach(EroticLiterature.Heat.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Picker("Told in", selection: $voice) {
                        ForEach(EroticLiterature.Voice.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                    }
                }
                .disabled(job != nil)
                if let note = chat.literatureNote {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(note)
                        }
                    }
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(.orange)
                    }
                }
                Section {
                    Button(job == nil ? "Write the story" : "Stop") {
                        if job != nil {
                            job?.cancel()
                            job = nil
                            return
                        }
                        start()
                    }
                    .disabled(job == nil && request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("New After Dark story")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func start() {
        guard FeatureFlags.eroticLiteratureOn else {
            error = StoryProblem.unavailable.localizedDescription
            return
        }
        guard case .ready = modelStore.state else {
            error = "Her chat model isn't on this phone yet."
            return
        }
        let ask = EroticLiterature.steered(request,
                                           tone: EroticLiterature.Tone(rawValue: tone) ?? .any,
                                           heat: EroticLiterature.Heat(rawValue: heat) ?? .any,
                                           voice: EroticLiterature.Voice(rawValue: voice) ?? .any)
        error = nil
        job = Task {
            do {
                let written = try await chat.writeStory(request: ask, modelStore: modelStore, settings: settings)
                guard !Task.isCancelled, FeatureFlags.eroticLiteratureOn else { return }
                let story = LiteratureStory(
                    title: written.title,
                    request: ask.trimmingCharacters(in: .whitespacesAndNewlines),
                    body: written.body
                )
                context.insert(story)
                do {
                    try context.save()
                } catch {
                    context.delete(story)
                    throw error
                }
                job = nil
                onDone(story)
            } catch is CancellationError {
                job = nil
            } catch {
                self.error = error.localizedDescription
                job = nil
            }
        }
    }
}

/// How to lay out a story request so the 300 words go furthest. Structure only, no sample text.
private struct StoryPromptGuide: View {
    private let rows: [(String, String)] = [
        ("1", "Setting: where, who she is, the mood."),
        ("2", "The end it builds to."),
        ("3", "Beats in order: what happens, then what she does, then any other detail."),
        ("4", "Repeat beat, action, detail as many times as you like."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("How to write it")
                .font(.caption.weight(.semibold))
            ForEach(rows, id: \.0) { row in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.0).font(.caption.monospacedDigit().weight(.semibold))
                    Text(row.1).font(.caption)
                }
            }
            Text("Setting · End · Beat → action → detail · Beat → action → detail …")
                .font(.caption2.monospaced())
                .padding(.top, 2)
            Text("Short phrases work best. Separate beats with \"then\" or a semicolon.")
                .font(.caption2)
        }
        .foregroundStyle(.secondary)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }
}

/// One saved story, read inside Hope like a book page: a serif title, a quiet byline, comfortable
/// line length and spacing, real paragraphs and scene breaks. Nothing is exported.
struct LiteratureReader: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let story: LiteratureStory
    @State private var confirmDelete = false
    /// Reading size, kept on this phone: 0 smaller, 1 normal, 2 larger, 3 largest.
    @AppStorage("storyTextSize") private var textSize = 1

    private var bodySize: CGFloat { [16, 18, 20, 23][min(3, max(0, textSize))] }
    /// Laid out once; a whole book can be thousands of paragraphs.
    @State private var blocks: [StoryLayout.Block] = []
    @State private var alongNote: String?
    private var title: String { story.title.isEmpty ? "Story" : story.title }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(spacing: 0) {
                header
                    .padding(.bottom, 28)
                LazyVStack(alignment: .leading, spacing: bodySize * 0.9) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                        Group {
                        switch block {
                        case .paragraph(let text):
                            Text(text)
                                .font(.system(size: bodySize, design: .serif))
                                .lineSpacing(bodySize * 0.42)
                                .foregroundStyle(Color.primary.opacity(0.9))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        case .sceneBreak:
                            Text("⁂")
                                .font(.system(size: bodySize, design: .serif))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .accessibilityLabel("Scene break")
                        }
                        }
                        .id(index)
                        .onAppear { reached(index) }
                    }
                }
                .textSelection(.enabled)
                Text("The End")
                    .font(.system(.footnote, design: .serif).smallCaps())
                    .tracking(2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 36)
                    .padding(.bottom, 24)
            }
            // A book-like measure: about 60 to 70 characters a line, centered on wide screens.
            .frame(maxWidth: 560)
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            if blocks.isEmpty { blocks = StoryLayout.blocks(story.body, title: story.title) }
            if story.readParagraph > 2 {
                let target = min(story.readParagraph, max(blocks.count - 1, 0))
                DispatchQueue.main.async { proxy.scrollTo(target, anchor: .top) }
            }
        }
        .onChange(of: ReadAloudCenter.shared.currentBlock) {
            // Follows her voice through the book while she reads this one.
            guard ReadAloudCenter.shared.storyID == story.id, let block = ReadAloudCenter.shared.currentBlock else { return }
            withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(block, anchor: .top) }
        }
        }
        .onDisappear { try? context.save() }
        .safeAreaInset(edge: .bottom, spacing: 0) { ReadAloudBar() }
        .background(Color(white: 0.06))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    let reading = ReadAloudCenter.shared
                    if reading.storyID == story.id { reading.togglePause() } else { reading.start(story) }
                } label: {
                    Image(systemName: ReadAloudCenter.shared.storyID == story.id && ReadAloudCenter.shared.isPlaying
                          ? "pause.circle" : "headphones")
                }
                .accessibilityLabel(ReadAloudCenter.shared.storyID == story.id ? "Pause or play reading" : "Read it to me")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Larger text", systemImage: "textformat.size.larger") { textSize = min(3, textSize + 1) }
                        .disabled(textSize >= 3)
                    Button("Smaller text", systemImage: "textformat.size.smaller") { textSize = max(0, textSize - 1) }
                        .disabled(textSize <= 0)
                    Divider()
                    Button("Talk about it with her", systemImage: "bubble.left.and.text.bubble.right") { readAlong() }
                    Divider()
                    Button("Delete story", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: {
                    Image(systemName: "textformat.size")
                }
                .accessibilityLabel("Reading options")
            }
        }
        .confirmationDialog("Delete this story?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                context.delete(story)
                try? context.save()
                dismiss()
            }
        }
    }

    /// The furthest paragraph he has scrolled to, kept so the book opens there next time.
    private func reached(_ index: Int) {
        if index > story.readParagraph + 4 || index < story.readParagraph - 40 { story.readParagraph = index }
    }

    /// Tells her which book he's in and where, for the next couple of hours of chat.
    private func readAlong() {
        let paragraphs = blocks.compactMap { block -> String? in
            if case .paragraph(let text) = block { return text }
            return nil
        }
        let ratio = blocks.isEmpty ? 0 : Double(story.readParagraph) / Double(blocks.count)
        let index = Int(ratio * Double(paragraphs.count))
        WorldContextCenter.shared.startReadingAlong(title: title, author: story.author,
                                                    passage: LibraryImport.passage(paragraphs: paragraphs, upTo: index))
        alongNote = "She knows you're reading this and where you are. Go back to the chat to talk about it."
    }

    private var header: some View {
        VStack(spacing: 12) {
            Text(title)
                .font(.system(size: 30, weight: .semibold, design: .serif))
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(story.wordCount.formatted()) words · \(EroticLiterature.readingMinutes(story.wordCount)) min read · \(story.createdAt.formatted(date: .abbreviated, time: .omitted))")
                .font(.system(.caption, design: .serif))
                .foregroundStyle(.secondary)
            Rectangle()
                .fill(Color.secondary.opacity(0.4))
                .frame(width: 48, height: 1)
                .padding(.top, 4)
            if let alongNote {
                Text(alongNote).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if !story.author.isEmpty {
                Text(story.author).font(.system(.subheadline, design: .serif)).foregroundStyle(.secondary)
            }
            if !story.request.isEmpty {
                Text(EroticLiterature.isGuided(story.request)
                     ? "Guided · " + EroticLiterature.withoutGuidedTag(story.request)
                     : story.request)
                    .font(.system(.footnote, design: .serif).italic())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 12)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }
}

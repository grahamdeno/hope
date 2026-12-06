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
            "Erotic literature is off. Turn it on in Settings."
        }
    }
}

/// Stories written in the Studio. They stay in the on-device store, with the comics and the chat.
struct LiteratureLibraryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \LiteratureStory.createdAt, order: .reverse) private var stories: [LiteratureStory]
    @State private var creating = false
    @State private var reading: LiteratureStory?
    @State private var importing = false
    @State private var findingClassic = false
    @State private var importNote: String?
    @State private var importBusy = false

    var body: some View {
        List {
            if importBusy || importNote != nil {
                Section {
                    if importBusy {
                        HStack(spacing: 10) { ProgressView(); Text("Reading the book…") }
                    }
                    if let importNote { Text(importNote).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            if stories.isEmpty {
                ContentUnavailableView(
                    "No stories yet",
                    systemImage: "text.book.closed",
                    description: Text("Ask for one. She writes an original story of about a five-minute read. Everyone in it is a fictional adult.")
                )
            }
            ForEach(stories) { story in
                Button { reading = story } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(story.title.isEmpty ? "Story" : story.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text((story.author.isEmpty ? "" : story.author + " · ") + "\(story.wordCount.formatted()) words · \(EroticLiterature.readingMinutes(story.wordCount)) min · \(story.createdAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .onDelete { offsets in
                for index in offsets {
                    context.delete(stories[index])
                }
                try? context.save()
            }
        }
        .navigationTitle("Erotic literature")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("She writes a story", systemImage: "pencil.and.scribble") { creating = true }
                    Button("Import a book (PDF, EPUB, text)", systemImage: "doc.badge.plus") { importing = true }
                    Button("Find a classic (Project Gutenberg)", systemImage: "books.vertical") { findingClassic = true }
                } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add")
            }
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

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What the story is about", text: $request, axis: .vertical)
                        .lineLimit(3...8)
                        .disabled(job != nil)
                } footer: {
                    Text("About a five-minute read (around 1,150 words), written on this phone. Everyone in it is a fictional adult, never a real person. It stays inside Hope. You can close this page; the finished story is saved in the list.")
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
            .navigationTitle("New story")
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
                Text(story.request)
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

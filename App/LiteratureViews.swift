import SwiftUI
import SwiftData
import HopeCore

/// Why a story was not kept. The words stay general: no story text.
enum StoryProblem: LocalizedError {
    case refused
    case unfinished

    var errorDescription: String? {
        switch self {
        case .refused:
            "She can't write that. Everyone in a story is a fictional adult, and never a real person."
        case .unfinished:
            "She couldn't finish a story. Try again."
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
        return story.readParagraph >= max(total(story) - 3, 1) ? .finished : .reading
    }

    /// Paragraphs in the book as the reader lays it out.
    static func total(_ story: LiteratureStory) -> Int {
        let key = "\(story.id)-\(story.wordCount)"
        if let count = paragraphs[key] { return count }
        let count = StoryLayout.blocks(story.body, title: story.title).count
        paragraphs[key] = count
        return count
    }

    /// 0...1 through the book.
    static func fraction(_ story: LiteratureStory) -> Double {
        ShelfProgress.fraction(read: story.readParagraph, total: total(story))
    }

    /// Marks it finished (the last paragraph) or back to the start.
    static func mark(_ story: LiteratureStory, finished: Bool) {
        story.readParagraph = finished ? max(total(story) - 1, 3) : 0
    }
}

/// A tall 2:3 title cover: a color from the title, the title in a book face, the author, and small marks for
/// After Dark, where it came from, and how far he's read.
struct BookCover: View {
    let story: LiteratureStory

    private var title: String { story.title.isEmpty ? "Untitled" : story.title }
    private var isAfterDark: Bool { story.source.isEmpty }

    private var colors: [Color] { Self.colors(story) }

    /// The cover's two colors: a color from the title (After Dark stories get plum).
    static func colors(_ story: LiteratureStory) -> [Color] {
        if story.source.isEmpty { return [Color(red: 0.16, green: 0.05, blue: 0.14), Color(red: 0.42, green: 0.08, blue: 0.22)] }
        let title = story.title.isEmpty ? "Untitled" : story.title
        let palette: [(Double, Double, Double)] = [(0.13, 0.25, 0.38), (0.30, 0.18, 0.12), (0.12, 0.30, 0.24),
                                                   (0.32, 0.27, 0.12), (0.22, 0.16, 0.34), (0.35, 0.14, 0.14)]
        let hash = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let (r, g, b) = palette[hash % palette.count]
        return [Color(red: r, green: g, blue: b), Color(red: r * 0.55, green: g * 0.55, blue: b * 0.55)]
    }

    /// One flat color for small spines and wide tiles.
    static func baseColor(_ story: LiteratureStory) -> Color {
        story.source.isEmpty ? Color(red: 0.32, green: 0.12, blue: 0.26) : colors(story)[0]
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
    @AppStorage("storyMinutes") private var minutes = EroticLiterature.ReadLength.five.rawValue
    @AppStorage("storyChoices") private var choicesOn = false
    /// Write tonight: saved now, written in Night mode on the charger (keeps the phone cool by day).
    @AppStorage("storyWriteTonight") private var writeTonight = false
    @State private var savedForTonight = false
    @State private var job: Task<Void, Never>?
    @State private var error: String?
    /// The dark writing screen while she writes (his heat request; a tap leaves it).
    @State private var darkWriting = false
    @AppStorage("storyDarkScreen") private var darkScreen = true
    /// Categories: the one picked, and the story drafted from it.
    @State private var categories = StoryCategoryStore.shared
    @State private var active: StoryCategory?
    @State private var recipe = StoryRecipe()
    @State private var editing: EditTarget?
    @State private var namingFavorite = false
    @State private var favoriteName = ""

    private struct EditTarget: Identifiable {
        let category: StoryCategory
        let isNew: Bool
        var id: UUID { category.id }
    }

    private var promptWords: Int { active == nil ? EroticLiterature.promptWords(request) : recipe.words }
    private var overLimit: Bool { promptWords > EroticLiterature.promptWordLimit }
    private var canStart: Bool {
        active == nil ? !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : !recipe.request.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                categorySection
                if let category = active {
                    StoryRecipeSections(recipe: $recipe, category: category)
                        .disabled(job != nil)
                    Section {
                        counter
                    } footer: {
                        lengthNote
                    }
                } else {
                    freeTextSection
                }
                pickerSection
                againSection
                statusSections
                Section {
                    Button(job == nil ? (writeTonight ? "Save for tonight" : "Write the story") : "Stop") {
                        if job != nil {
                            job?.cancel()
                            job = nil
                            return
                        }
                        start()
                    }
                    .disabled(job == nil && !canStart)
                    if active != nil, job == nil {
                        Button("Save as favorite", systemImage: "star") {
                            favoriteName = active?.displayName ?? ""
                            namingFavorite = true
                        }
                    }
                }
            }
            .navigationTitle("New After Dark story")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .sheet(item: $editing) { target in
                StoryCategoryEditor(category: target.category, isNew: target.isNew) { saved in
                    categories.save(saved)
                    if active?.id == saved.id || target.isNew { pick(saved) }
                } onDelete: { gone in
                    categories.delete(gone)
                    if active?.id == gone.id { active = nil }
                }
            }
            .storyWritingScreen(isPresented: $darkWriting)
            .alert("Saved for tonight", isPresented: $savedForTonight) {
                Button("OK") { dismiss() }
            } message: {
                Text("Start Night mode tonight with the phone on the charger (Jobs > Night mode) and she writes it there. It'll be under New from her in the morning.")
            }
            .alert("Save as favorite", isPresented: $namingFavorite) {
                TextField("Name", text: $favoriteName)
                Button("Save") { categories.addFavorite(name: favoriteName, recipe: recipe) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It shows first in your cards. One tap loads it.")
            }
        }
    }

    // MARK: Sections

    private var categorySection: some View {
        Section {
            StoryCategoryBar(store: categories, activeID: active?.id,
                             onPick: { category in
                                 if active?.id == category.id { active = nil } else { pick(category) }
                             },
                             onFavorite: loadFavorite,
                             onSurprise: surprise,
                             onNew: { editing = EditTarget(category: StoryCategory(), isNew: true) },
                             onEdit: { editing = EditTarget(category: $0, isNew: false) })
                .disabled(job != nil)
        } header: {
            Text("Your categories")
        } footer: {
            Text(categories.categories.isEmpty
                 ? "Set up a category once, then start a story from it with one tap."
                 : "Tap a category to draft a story from it, tap it again to write freely. Press and hold to edit.")
        }
    }

    private var freeTextSection: some View {
        Section {
            TextField("What the story is about", text: $request, axis: .vertical)
                .lineLimit(3...12)
                .disabled(job != nil)
            counter
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                StoryPromptGuide()
                lengthNote
            }
        }
    }

    private var counter: some View {
        HStack {
            Spacer()
            Text("\(promptWords)/\(EroticLiterature.promptWordLimit) words")
                .font(.caption.monospacedDigit())
                .foregroundStyle(overLimit ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .accessibilityLabel(overLimit
                    ? "\(promptWords - EroticLiterature.promptWordLimit) words over; she reads the first \(EroticLiterature.promptWordLimit)"
                    : "\(EroticLiterature.promptWordLimit - promptWords) words left")
        }
    }

    @ViewBuilder
    private var lengthNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            if overLimit {
                Text("She reads the first \(EroticLiterature.promptWordLimit) words. Trim the rest or it's left out.")
                    .foregroundStyle(.orange)
            }
            Text(lengthText)
        }
    }

    /// "About an 8-minute read (around 1,840 words) …", with a rough writing time for long ones.
    private var lengthText: String {
        let length = EroticLiterature.ReadLength.nearest(minutes)
        let parts = EroticLiterature.plan(words: length.words).count
        let words = length.words.formatted()
        var text = "About a \(length.rawValue)-minute read (around \(words) words), written on this phone in \(parts) parts"
        text += parts > 4 ? ", roughly \(parts) to \(parts * 3 / 2) minutes of writing, longer if the phone needs to cool. " : ". "
        text += "Everyone in it is a fictional adult, never a real person, and it never uses your real details. It stays inside Hope. You can close this page; the finished story is saved in the list."
        return text
    }

    private var pickerSection: some View {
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
            VStack(alignment: .leading, spacing: 6) {
                Text("Length")
                Picker("Length", selection: $minutes) {
                    ForEach(EroticLiterature.ReadLength.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .onChange(of: minutes) { _, value in
                    if active != nil { recipe.minutes = value }
                }
            }
            Picker("When", selection: $writeTonight) {
                Text("Write now").tag(false)
                Text("Write tonight").tag(true)
            }
            .pickerStyle(.segmented)
            Toggle("Let me choose at key moments", isOn: $choicesOn)
                .onChange(of: choicesOn) { _, value in
                    if active != nil { recipe.choices = value }
                }
            if !writeTonight {
                Toggle("Dark screen while she writes", isOn: $darkScreen)
            }
        }
        .disabled(job != nil)
    }

    /// "Again, but…": one tap rewrites the last story from a category with a change.
    @ViewBuilder
    private var againSection: some View {
        if job == nil, let last = categories.last, let category = categories.category(last.categoryID) {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(StoryTweak.allCases, id: \.self) { tweak in
                            Button(tweak.rawValue) {
                                let next = category.applying(tweak, to: last)
                                pick(category, recipe: next)
                                start(category: category, recipe: next)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            } header: {
                Text("Again, but… (\(category.displayName))")
            }
        }
    }

    @ViewBuilder
    private var statusSections: some View {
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
    }

    // MARK: Actions

    /// Picks a category: its Told in, Tone and Heat, and a drafted story (or the one given).
    private func pick(_ category: StoryCategory, recipe given: StoryRecipe? = nil) {
        active = category
        var drafted = given ?? category.draft(avoiding: categories.last)
        if drafted.minutes == nil { drafted.minutes = category.length.rawValue }
        recipe = drafted
        voice = category.voice
        tone = category.tone
        heat = category.heat
        minutes = drafted.minutes ?? category.length.rawValue
        choicesOn = drafted.choices ?? category.choices
    }

    private func loadFavorite(_ favorite: StoryFavorite) {
        guard let category = categories.category(favorite.recipe.categoryID) else { return }
        pick(category, recipe: favorite.recipe)
    }

    /// One tap: a random category, drafted and started.
    private func surprise() {
        guard let category = categories.categories.randomElement() else { return }
        let drafted = category.draft(avoiding: categories.last)
        pick(category, recipe: drafted)
        start(category: category, recipe: drafted)
    }

    /// Writes the story. A category and recipe passed in win over the screen's (one-tap starts).
    private func start(category picked: StoryCategory? = nil, recipe given: StoryRecipe? = nil) {
        guard case .ready = modelStore.state else {
            error = "Her chat model isn't on this phone yet."
            return
        }
        let category = picked ?? active
        let used = given ?? recipe
        let typed = category == nil ? request : used.request
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let ask = EroticLiterature.steered(typed,
                                           tone: EroticLiterature.Tone(rawValue: category?.tone ?? tone) ?? .any,
                                           heat: EroticLiterature.Heat(rawValue: category?.heat ?? heat) ?? .any,
                                           voice: EroticLiterature.Voice(rawValue: category?.voice ?? voice) ?? .any)
        let brief = category?.brief ?? ""
        let length = category == nil ? minutes : (used.minutes ?? category?.length.rawValue ?? minutes)
        let offerChoices = category == nil ? choicesOn : (used.choices ?? category?.choices ?? choicesOn)
        error = nil
        if writeTonight {
            guard !EroticLiterature.rejectsRequest(ask), !EroticLiterature.rejectsDraft(brief) else {
                error = StoryProblem.refused.localizedDescription
                return
            }
            TonightStories.shared.add(TonightStory(request: ask, brief: brief, minutes: length, choices: offerChoices,
                                                   recipe: category == nil ? nil : used))
            savedForTonight = true
            return
        }
        darkWriting = true
        job = Task {
            defer { darkWriting = false }
            do {
                let written = try await chat.writeStory(request: ask, brief: brief, minutes: length, choices: offerChoices,
                                                        modelStore: modelStore, settings: settings)
                guard !Task.isCancelled else { return }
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
                if let run = written.run { StoryRunStore.shared.set(run, for: story.id) }
                if category != nil { categories.remember(used) }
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
    @State private var editing = false
    /// When this sitting began, for the shelf's nightly minutes (nil while she reads it aloud, which counts itself).
    @State private var sittingStart: Date?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// Review 2, N22: the paragraph on screen now (for the progress line and "min left"), whether the
    /// top bar is tucked away while he reads down, and a request to jump back to her voice.
    @State private var hereIndex = 0
    @State private var chromeHidden = false
    @State private var backToVoice = 0
    private var title: String { story.title.isEmpty ? "Story" : story.title }
    /// She's reading this story aloud now (words become taps that move her; selection is off).
    private var readingThis: Bool { ReadAloudCenter.shared.storyID == story.id }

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
                            if readingThis {
                                // She's reading this one: her sentence is lit and a tapped word moves her there.
                                ReadAlongParagraph(index: index, text: text, size: bodySize)
                            } else {
                                Text(text)
                                    .font(.system(size: bodySize, design: .serif))
                                    .lineSpacing(bodySize * 0.42)
                                    .foregroundStyle(Color.primary.opacity(0.9))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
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
                if let run = StoryRunStore.shared.run(for: story.id), run.isWaiting {
                    StoryChoicePanel(story: story, run: run) { _ in
                        blocks = StoryLayout.blocks(story.body, title: story.title)
                    }
                } else {
                    Text("The End")
                        .font(.system(.footnote, design: .serif).smallCaps())
                        .tracking(2)
                        .foregroundStyle(.secondary)
                        .padding(.top, 36)
                        .padding(.bottom, 24)
                }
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
        .onChange(of: ReadAloudCenter.shared.currentBlock) { old, _ in
            // Follows her voice through the book while she reads this one, unless he has scrolled away
            // (then "Back to her voice" brings him there).
            guard ReadAloudCenter.shared.storyID == story.id, let block = ReadAloudCenter.shared.currentBlock else { return }
            if let old, abs(hereIndex - old) > 4 { return }
            withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(block, anchor: .top) }
        }
        .onChange(of: backToVoice) {
            guard let block = ReadAloudCenter.shared.currentBlock else { return }
            withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(block, anchor: .top) }
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { old, new in
            // The top bar tucks away while he reads down and comes back when he scrolls up (never with VoiceOver).
            guard !voiceOver else { if chromeHidden { chromeHidden = false }; return }
            let hide = new > old + 2 && new > 120
            let show = new < old - 8 || new < 60
            if hide, !chromeHidden { chromeHidden = true } else if show, chromeHidden { chromeHidden = false }
        }
        }
        .toolbar(chromeHidden ? .hidden : .visible, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) { progressLine }
        .onAppear {
            story.lastOpenedAt = Date()
            sittingStart = Date()
        }
        .onDisappear {
            endSitting()
            try? context.save()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { sittingStart = Date() } else { endSitting() }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if voiceIsAway {
                    Button { backToVoice += 1 } label: {
                        Label("Back to her voice", systemImage: "arrow.uturn.down")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(Theme.surfaceToast, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 8)
                }
                if ReadAloudCenter.shared.storyID == story.id { ReadingPaceBar() }
                ReadAloudBar()
            }
        }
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
                } label: {
                    Image(systemName: "textformat.size")
                }
                .accessibilityLabel("Text size")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Talk about it with her", systemImage: "bubble.left.and.text.bubble.right") { readAlong() }
                    PrepareAudioMenu(story: story)
                    Button("Edit title and text", systemImage: "pencil") { editing = true }
                    Divider()
                    Button("Delete story", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("More")
            }
        }
        .sheet(isPresented: $editing) {
            StoryEditSheet(story: story) {
                blocks = StoryLayout.blocks(story.body, title: story.title)
            }
        }
        .confirmationDialog("Delete this story?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                StoryRunStore.shared.set(nil, for: story.id)
                context.delete(story)
                try? context.save()
                dismiss()
            }
        }
    }

    /// Adds this sitting to tonight's minutes, unless she was reading it aloud (that time counts itself).
    private func endSitting() {
        guard let start = sittingStart else { return }
        sittingStart = nil
        if !readingThis { ShelfStore.shared.addReading(Date().timeIntervalSince(start)) }
    }

    /// The furthest paragraph he has scrolled to, kept so the book opens there next time.
    private func reached(_ index: Int) {
        hereIndex = index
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

    /// How far through he is, by paragraph (0 to 1).
    private var fraction: Double {
        guard blocks.count > 1 else { return 0 }
        return min(1, max(0, Double(hereIndex) / Double(blocks.count - 1)))
    }

    /// "12 min left", from the story's reading time and where he is.
    private var minutesLeft: Int {
        Int((Double(EroticLiterature.readingMinutes(story.wordCount)) * (1 - fraction)).rounded(.up))
    }

    /// She's reading this story aloud and he has scrolled more than a few paragraphs away from her.
    private var voiceIsAway: Bool {
        guard readingThis, let block = ReadAloudCenter.shared.currentBlock else { return false }
        return abs(block - hereIndex) > 4
    }

    /// A hairline of progress under the top bar, and the time left.
    private var progressLine: some View {
        VStack(spacing: 2) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.08))
                    Rectangle().fill(Theme.accentTint).frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 2)
            if !chromeHidden, hereIndex > 0 {
                Text(minutesLeft <= 0 ? "Almost done" : "\(minutesLeft) min left")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Int(fraction * 100)) percent read, \(max(0, minutesLeft)) minutes left")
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

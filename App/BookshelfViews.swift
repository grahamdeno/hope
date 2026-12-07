import SwiftUI
import SwiftData
import HopeCore

/// Her bookshelf (Graham approved the mockup): one scrolling page for everything she and he read. A "Pick up
/// where you left off" card, the nightly "Reading together" ring and streak, a kinds bar (All, Books, Comics,
/// After Dark), what's new from her, the shelves he names, then every cover with its progress. Covers are drawn
/// from the title (no photo model). Her line on the card is written only when her chat model is already loaded.
struct LiteratureLibraryView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    @Query(sort: \LiteratureStory.createdAt, order: .reverse) private var stories: [LiteratureStory]
    @Query(sort: \Comic.createdAt, order: .reverse) private var comics: [Comic]

    @State private var kind: ShelfKind
    @State private var sort: ShelfSort = .recent
    @State private var shelfID: UUID?
    @State private var detail: LiteratureStory?
    @State private var reading: LiteratureStory?
    @State private var readingComic: Comic?
    @State private var editingComic: Comic?
    @State private var creating = false
    @State private var newComic = false
    @State private var importing = false
    @State private var findingClassic = false
    @State private var pasting = false
    @State private var addingLink = false
    @State private var renamingComic: Comic?
    @State private var renameText = ""
    @State private var importNote: String?
    @State private var importBusy = false
    @State private var naming = false
    @State private var shelfName = ""
    @State private var renaming: BookShelf?
    @State private var pendingDelete: LiteratureStory?
    @State private var pendingComicDelete: Comic?
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var confirmDeleteMany = false
    private let afterDark = FeatureFlags.eroticLiteratureOn
    private var shelf: ShelfStore { ShelfStore.shared }

    /// Where it opens: everything, or her After Dark stories.
    enum ShelfFilter { case all, afterDark, comics }

    init(filter: ShelfFilter = .all) {
        switch filter {
        case .all: _kind = State(initialValue: .all)
        case .afterDark: _kind = State(initialValue: .afterDark)
        case .comics: _kind = State(initialValue: .comics)
        }
    }

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3)

    // MARK: What's shown

    private func fits(_ story: LiteratureStory) -> Bool {
        switch kind {
        case .all: true
        case .books: !story.source.isEmpty
        case .comics: false
        case .afterDark: story.source.isEmpty
        }
    }

    /// The book he was in last, partway through.
    private var continueBook: LiteratureStory? {
        guard kind != .comics else { return nil }
        return stories.filter { fits($0) && BookProgress.state($0) == .reading }
            .max { ($0.lastOpenedAt ?? $0.createdAt) < ($1.lastOpenedAt ?? $1.createdAt) }
    }

    /// Her stories he hasn't opened (last two weeks) and comics marked New.
    private var fresh: [ShelfItem] {
        let cutoff = Date().addingTimeInterval(-14 * 86_400)
        var items: [ShelfItem] = []
        if kind == .all || kind == .afterDark {
            items += stories.filter { $0.source.isEmpty && $0.lastOpenedAt == nil && $0.readParagraph <= 2 && $0.createdAt > cutoff }
                .map(ShelfItem.book)
        }
        if kind == .all || kind == .comics {
            items += comics.filter(\.isNew).map(ShelfItem.comic)
        }
        return items.sorted { $0.date > $1.date }
    }

    private var gridItems: [ShelfItem] {
        let held = shelfID.flatMap { id in shelf.shelves.first { $0.id == id } }
        var items: [ShelfItem] = stories.filter(fits).map(ShelfItem.book)
        if kind == .all || kind == .comics { items += comics.map(ShelfItem.comic) }
        if let held { items = items.filter { held.holds($0.id) } }
        items = items.filter { sort.includes($0) }
        return items.sorted { $0.date > $1.date }
    }

    private var gridTitle: String {
        if let id = shelfID, let held = shelf.shelves.first(where: { $0.id == id }) { return held.name }
        if sort != .recent { return sort.rawValue }
        return kind == .all ? "Everything" : kind.rawValue
    }

    private var kinds: [ShelfKind] { ShelfKind.allCases.filter { $0 != .afterDark || afterDark } }

    // MARK: Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                status
                if stories.isEmpty && comics.isEmpty {
                    ContentUnavailableView(
                        "Her bookshelf is empty",
                        systemImage: "books.vertical",
                        description: Text("Send her a book with + in the chat, add one here, or ask her for a story or a comic.")
                    )
                    .padding(.top, 60)
                } else {
                    top
                    shelvesRow
                    grid
                }
            }
            .padding(.bottom, 110)
        }
        .modifier(GridScrollEdge())
        .navigationTitle(kind == .afterDark ? "After Dark" : "Her bookshelf")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if !(stories.isEmpty && comics.isEmpty) {
                ToolbarItem(placement: .primaryAction) {
                    Button(selecting ? "Cancel" : "Select") {
                        selecting.toggle()
                        if !selecting { selected = [] }
                    }
                }
            }
            if !selecting { ToolbarItem(placement: .primaryAction) { addMenu } }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting {
                let total = gridItems.count
                ComicSelectionBar(count: pickedItems.count, total: total, noun: "item",
                                  onToggleAll: {
                                      if pickedItems.count == total { selected = [] } else { selected = Set(gridItems.map(\.id)) }
                                  },
                                  onDelete: { confirmDeleteMany = true })
            } else {
                ShelfPlayerBar()
            }
        }
        .modifier(ShelfSheets(importing: $importing, pasting: $pasting, addingLink: $addingLink, findingClassic: $findingClassic,
                              creating: $creating, newComic: $newComic, importBusy: $importBusy,
                              importNote: $importNote, reading: $reading, editingComic: $editingComic))
        .navigationDestination(item: $detail) { BookPageView(story: $0) }
        .navigationDestination(item: $reading) { LiteratureReader(story: $0) }
        .navigationDestination(item: $editingComic) { ComicEditor(comic: $0) }
        .fullScreenCover(item: $readingComic) { comic in
            ComicReader(pages: comic.pages, title: comic.title, cover: comic.coverFileName, images: comic.importedPages,
                        hearted: comic.hearted,
                        onHeart: { comic.hearted.toggle(); try? context.save() },
                        onHeartPanel: { ComicJobs.shared.toggleHeart(comic, panelID: $0, context: context) },
                        onDelete: {
                            readingComic = nil
                            ComicActions.deleteAfterClose(comic, context: context)
                        },
                        onClose: { readingComic = nil })
        }
        .alert("Rename comic", isPresented: Binding(get: { renamingComic != nil }, set: { if !$0 { renamingComic = nil } })) {
            TextField("Title", text: $renameText)
            Button("Save") {
                renamingComic?.title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                try? context.save()
                renamingComic = nil
            }
            Button("Cancel", role: .cancel) { renamingComic = nil }
        }
        .alert("New shelf", isPresented: $naming) {
            TextField("Name", text: $shelfName)
            Button("Add") { shelf.addShelf(named: shelfName); shelfName = "" }
            Button("Cancel", role: .cancel) { shelfName = "" }
        } message: {
            Text("Name it anything. Add books from a cover's menu or its page.")
        }
        .alert("Rename shelf", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $shelfName)
            Button("Save") {
                if let renaming { shelf.rename(renaming.id, to: shelfName) }
                renaming = nil
                shelfName = ""
            }
            Button("Cancel", role: .cancel) { renaming = nil; shelfName = "" }
        }
        .confirmationDialog("Take this off her shelf?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let story = pendingDelete { ShelfActions.delete(story, context: context) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("It's deleted from Hope. This can't be undone.")
        }
        .confirmationDialog(ComicActions.confirmTitle(1), isPresented: Binding(
            get: { pendingComicDelete != nil }, set: { if !$0 { pendingComicDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let comic = pendingComicDelete { ComicActions.delete([comic], context: context) }
                pendingComicDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingComicDelete = nil }
        } message: {
            Text(ComicActions.note)
        }
        .confirmationDialog(deleteManyTitle, isPresented: $confirmDeleteMany, titleVisibility: .visible) {
            Button(pickedItems.count == 1 ? "Delete" : "Delete \(pickedItems.count)", role: .destructive) { deletePicked() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They're deleted from Hope, with their pictures and any prepared audio. This can't be undone.")
        }
        .onAppear(perform: askForLine)
        .onChange(of: continueBook?.id) { askForLine() }
    }

    private func askForLine() {
        guard let book = continueBook else { return }
        shelf.writeLineIfWarm(for: book, chat: chat, context: context, modelStore: modelStore, settings: settings)
    }

    @ViewBuilder private var status: some View {
        let tonight = TonightStories.shared
        if tonight.newOvernight > 0 || tonight.count > 0 {
            VStack(alignment: .leading, spacing: 4) {
                if tonight.newOvernight > 0 {
                    Label("\(tonight.newOvernight) \(tonight.newOvernight == 1 ? "story" : "stories") written overnight, under New from her.",
                          systemImage: "moon.stars.fill")
                }
                if tonight.count > 0 {
                    Label("\(tonight.count) \(tonight.count == 1 ? "story" : "stories") waiting for Night mode tonight.",
                          systemImage: "powerplug")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .onDisappear { TonightStories.shared.seenOvernight() }
        }
        if importBusy || importNote != nil {
            VStack(spacing: 6) {
                if importBusy {
                    HStack(spacing: 10) { ProgressView(); Text("Reading the book…") }
                }
                if let importNote { Text(importNote).font(.footnote).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity)
            .padding()
        }
    }

    @ViewBuilder private var top: some View {
        if let book = continueBook {
            ShelfContinueCard(story: book, line: shelf.line(for: book),
                              onRead: { reading = book },
                              onListen: { ReadAloudCenter.shared.start(book) })
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        ReadingTogetherCard()
            .padding(.horizontal, 16)
        ShelfKindBar(kinds: kinds, selected: $kind)
            .padding(.horizontal, 16)
            .padding(.top, 22)
        let new = fresh
        if !new.isEmpty {
            ShelfSectionHeader(title: "New from her", trailing: "\(new.count) new")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(new) { item in
                        Button { open(item) } label: { FreshTile(item: item) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var shelvesRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShelfSectionHeader(title: "Your shelves", trailing: nil)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(shelf.shelves) { held in
                        ShelfChip(shelf: held, covers: coverColors(held), selected: shelfID == held.id) {
                            shelfID = shelfID == held.id ? nil : held.id
                        }
                        .contextMenu {
                            Button("Rename", systemImage: "pencil") { shelfName = held.name; renaming = held }
                            Button("Delete shelf", systemImage: "trash", role: .destructive) {
                                if shelfID == held.id { shelfID = nil }
                                shelf.removeShelf(held.id)
                            }
                        }
                    }
                    Button { naming = true } label: {
                        Label("New shelf", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 48)
                            .modifier(GlassField(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func coverColors(_ held: BookShelf) -> [Color] {
        held.items.prefix(3).map { id in
            if let story = stories.first(where: { $0.id == id }) { return BookCover.baseColor(story) }
            return Color(white: 0.3)
        }
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(gridTitle).font(.title2.bold())
                Spacer()
                Menu {
                    Picker("Show", selection: $sort) {
                        ForEach(ShelfSort.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
                    }
                } label: {
                    Label(sort == .recent ? "Recent" : sort.rawValue, systemImage: "chevron.down")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            let items = gridItems
            if items.isEmpty {
                Text("Nothing here yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
            }
            LazyVGrid(columns: Self.columns, spacing: 18) {
                ForEach(items) { item in
                    if selecting {
                        pickCell(item)
                    } else {
                        gridCell(item)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
        }
    }

    /// A cover while Select is on: a tap picks it.
    private func pickCell(_ item: ShelfItem) -> some View {
        let picked = selected.contains(item.id)
        return Button {
            if picked { selected.remove(item.id) } else { selected.insert(item.id) }
        } label: {
            Group {
                switch item {
                case .book(let story): ShelfBookCell(story: story)
                case .comic(let comic): ShelfComicCell(comic: comic)
                }
            }
            .overlay(alignment: .topTrailing) { TilePickMark(picked: picked) }
            .opacity(picked ? 0.75 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityLabel(itemLabel(item))
    }

    private func itemLabel(_ item: ShelfItem) -> String {
        switch item {
        case .book(let story): BookCover.label(story)
        case .comic(let comic): "Comic: " + (comic.title.isEmpty ? "Untitled" : comic.title)
        }
    }

    /// What Select has picked, in the grid as it is now.
    private var pickedItems: [ShelfItem] { gridItems.filter { selected.contains($0.id) } }

    private var deleteManyTitle: String {
        let picked = pickedItems
        let comicCount = picked.filter { if case .comic = $0 { true } else { false } }.count
        if comicCount == picked.count { return ComicActions.confirmTitle(comicCount) }
        if comicCount == 0 { return picked.count == 1 ? "Take this off her shelf?" : "Delete \(picked.count) books?" }
        return "Delete \(picked.count) items?"
    }

    private func deletePicked() {
        var books: [LiteratureStory] = []
        var picks: [Comic] = []
        for item in pickedItems {
            switch item {
            case .book(let story): books.append(story)
            case .comic(let comic): picks.append(comic)
            }
        }
        for story in books { ShelfActions.delete(story, context: context) }
        if !picks.isEmpty { ComicActions.delete(picks, context: context) }
        selected = []
        selecting = false
    }

    @ViewBuilder private func gridCell(_ item: ShelfItem) -> some View {
        switch item {
        case .book(let story):
            Button { detail = story } label: { ShelfBookCell(story: story) }
                .buttonStyle(.plain)
                .accessibilityLabel(BookCover.label(story))
                .contextMenu {
                    Button("Read", systemImage: "book") { reading = story }
                    Button("Read to me", systemImage: "waveform") { ReadAloudCenter.shared.start(story) }
                    PrepareAudioMenu(story: story)
                    ShelfMenu(item: story.id)
                    Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = story }
                }
        case .comic(let comic):
            Button { open(item) } label: { ShelfComicCell(comic: comic) }
                .buttonStyle(.plain)
                .accessibilityLabel("Comic: " + (comic.title.isEmpty ? "Untitled" : comic.title))
                .contextMenu {
                    if ShelfItem.readable(comic) {
                        Button("Read", systemImage: "book") { open(item) }
                    }
                    if comic.isImported {
                        Button("Rename", systemImage: "pencil") {
                            renameText = comic.title
                            renamingComic = comic
                        }
                    } else {
                        Button("Edit", systemImage: "pencil") { editingComic = comic }
                    }
                    ShelfMenu(item: comic.id)
                    Button("Delete", systemImage: "trash", role: .destructive) { pendingComicDelete = comic }
                }
        }
    }

    private func open(_ item: ShelfItem) {
        switch item {
        case .book(let story):
            detail = story
        case .comic(let comic):
            if comic.isNew {
                comic.isNew = false
                try? context.save()
            }
            if ShelfItem.readable(comic) { readingComic = comic } else { editingComic = comic }
        }
    }

    private var addMenu: some View {
        Menu {
            if afterDark {
                Button("She writes an After Dark story", systemImage: "moon.stars") { creating = true }
            }
            Button("New comic", systemImage: "rectangle.split.2x2") { newComic = true }
            Button("Add from link", systemImage: "link") { addingLink = true }
            Button("Paste a story", systemImage: "doc.on.clipboard") { pasting = true }
            Button("Import a book (PDF, EPUB, text)", systemImage: "doc.badge.plus") { importing = true }
            Button("Find a classic (Project Gutenberg)", systemImage: "books.vertical") { findingClassic = true }
            Divider()
            Button("New shelf", systemImage: "plus.rectangle.on.rectangle") { naming = true }
        } label: { Image(systemName: "plus") }
        .accessibilityLabel("Add")
    }
}

// MARK: - Pieces

enum ShelfKind: String, CaseIterable, Identifiable {
    case all = "All", books = "Books", comics = "Comics", afterDark = "After Dark"
    var id: String { rawValue }
}

/// The grid's menu: by recent, or only some.
enum ShelfSort: String, CaseIterable, Identifiable {
    case recent = "Recent", reading = "Reading", finished = "Finished", unread = "Not started",
         imported = "Imported", gutenberg = "Gutenberg"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .recent: "clock"
        case .reading: "book"
        case .finished: "checkmark.circle"
        case .unread: "circle"
        case .imported: "doc"
        case .gutenberg: "building.columns"
        }
    }

    @MainActor func includes(_ item: ShelfItem) -> Bool {
        switch item {
        case .book(let story):
            switch self {
            case .recent: return true
            case .reading: return BookProgress.state(story) == .reading
            case .finished: return BookProgress.state(story) == .finished
            case .unread: return BookProgress.state(story) == .unread
            case .imported: return ["pdf", "epub", "txt", "pasted", "web"].contains(story.source)
            case .gutenberg: return story.source == "gutenberg"
            }
        case .comic(let comic):
            switch self {
            case .recent: return true
            case .unread: return comic.isNew
            default: return false
            }
        }
    }
}

enum ShelfItem: Identifiable {
    case book(LiteratureStory)
    case comic(Comic)

    var id: UUID {
        switch self {
        case .book(let story): story.id
        case .comic(let comic): comic.id
        }
    }

    var date: Date {
        switch self {
        case .book(let story): story.lastOpenedAt ?? story.createdAt
        case .comic(let comic): comic.createdAt
        }
    }

    static func readable(_ comic: Comic) -> Bool {
        comic.isImported || comic.pages.contains { page in page.panels.contains { $0.fileName != nil } }
    }
}

/// Deleting a book or story from the shelf or its page.
@MainActor
enum ShelfActions {
    static func delete(_ story: LiteratureStory, context: ModelContext) {
        if ReadAloudCenter.shared.storyID == story.id { ReadAloudCenter.shared.stop() }
        StoryRunStore.shared.set(nil, for: story.id)
        ShelfStore.shared.forget(story.id)
        AudioPrep.shared.remove(story)
        context.delete(story)
        try? context.save()
    }

    /// How far through, and the line under a cover.
    static func progress(_ story: LiteratureStory) -> (fraction: Double, label: String) {
        switch BookProgress.state(story) {
        case .unread:
            return (0, story.source.isEmpty && story.lastOpenedAt == nil ? "New" : "\(EroticLiterature.readingMinutes(story.wordCount)) min")
        case .finished:
            return (1, "Finished")
        case .reading:
            let fraction = BookProgress.fraction(story)
            return (fraction, ShelfProgress.percent(fraction))
        }
    }
}

struct ShelfSectionHeader: View {
    let title: String
    let trailing: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.bold())
            Spacer()
            if let trailing { Text(trailing).font(.subheadline).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 10)
    }
}

/// Toggles for each of his shelves, in a cover's or a page's menu.
struct ShelfMenu: View {
    let item: UUID

    var body: some View {
        let shelves = ShelfStore.shared.shelves
        if !shelves.isEmpty {
            Menu("Shelves", systemImage: "books.vertical") {
                ShelfMenuItems(item: item)
            }
        }
    }
}

/// The big card at the top: the book he was in last, Read and Read to me, and her line when she has one.
struct ShelfContinueCard: View {
    let story: LiteratureStory
    let line: String?
    let onRead: () -> Void
    let onListen: () -> Void

    var body: some View {
        let progress = ShelfActions.progress(story)
        let left = EroticLiterature.readingMinutes(ShelfProgress.wordsLeft(words: story.wordCount, fraction: progress.fraction))
        VStack(alignment: .leading, spacing: 12) {
            Text("PICK UP WHERE YOU LEFT OFF")
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 14) {
                BookCover(story: story)
                    .frame(width: 104)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(story.title.isEmpty ? "Untitled" : story.title)
                        .font(.headline)
                        .lineLimit(3)
                    Text(story.author.isEmpty ? "\(left) min left" : "\(story.author) · \(left) min left")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    ShelfProgressBar(fraction: progress.fraction, finished: false)
                        .padding(.top, 6)
                    Text(progress.label).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    HStack(spacing: 8) {
                        Button(action: onRead) {
                            Text("Read")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(.white, in: Capsule())
                                .foregroundStyle(.black)
                        }
                        Button(action: onListen) {
                            Label("Read to me", systemImage: "waveform")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .modifier(GlassField(cornerRadius: 22))
                        }
                    }
                    .buttonStyle(.plain)
                }
                .frame(minHeight: 156)
            }
            if let line {
                Divider().overlay(.white.opacity(0.1))
                HStack(alignment: .top, spacing: 10) {
                    HerAvatar(size: 28)
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }
        }
        .padding(16)
        .modifier(GlassField(cornerRadius: 26))
        .animation(.easeInOut(duration: 0.3), value: line)
    }
}

struct ShelfProgressBar: View {
    let fraction: Double
    let finished: Bool
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.15))
                Capsule()
                    .fill(finished ? Color(red: 0.48, green: 0.82, blue: 0.63) : .white)
                    .frame(width: proxy.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Nightly minutes against his goal, nights in a row, and this week's dots. He sets the goal from its menu.
struct ReadingTogetherCard: View {
    private static let accent = Color(red: 1.0, green: 0.70, blue: 0.48)

    var body: some View {
        let store = ShelfStore.shared
        let now = Date()
        let tonight = store.log.minutes(on: now)
        let streak = store.log.streak(today: now)
        let goal = Double(store.goal)
        let week = store.log.week(today: now)
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(.white.opacity(0.15), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: min(tonight / max(goal, 1), 1))
                    .stroke(Self.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int(tonight.rounded()))").font(.subheadline.bold())
            }
            .frame(width: 52, height: 52)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(streak > 0 ? "Reading together · \(streak) night\(streak == 1 ? "" : "s")" : "Reading together")
                    .font(.subheadline.weight(.semibold))
                Text("\(Int(tonight.rounded())) of \(store.goal) min tonight")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                        VStack(spacing: 3) {
                            Circle()
                                .fill(dotColor(day.minutes, goal: goal))
                                .frame(width: 18, height: 18)
                            Text(day.date.formatted(.dateTime.weekday(.narrow)))
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 6)
            }
            Spacer(minLength: 0)
            Menu {
                Picker("Nightly goal", selection: Binding(get: { store.goal }, set: { store.goal = $0 })) {
                    ForEach(ReadingLog.goals, id: \.self) { Text("\($0) minutes").tag($0) }
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel("Nightly goal")
        }
        .padding(.vertical, 14)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .modifier(GlassField(cornerRadius: 22))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reading together: \(Int(tonight.rounded())) of \(store.goal) minutes tonight, \(streak) nights in a row")
    }

    private func dotColor(_ minutes: Double, goal: Double) -> Color {
        if minutes >= goal { return Self.accent }
        if minutes >= ReadingLog.nightMinutes { return Self.accent.opacity(0.55) }
        if minutes > 0 { return Self.accent.opacity(0.25) }
        return .white.opacity(0.12)
    }
}

/// All, Books, Comics, After Dark in one glass bar.
struct ShelfKindBar: View {
    let kinds: [ShelfKind]
    @Binding var selected: ShelfKind

    var body: some View {
        HStack(spacing: 0) {
            ForEach(kinds) { kind in
                Button {
                    withAnimation(.snappy) { selected = kind }
                } label: {
                    Text(kind.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(selected == kind ? Color.white : Color.white.opacity(0.6))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background {
                            if selected == kind { Capsule().fill(.white.opacity(0.22)) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == kind ? .isSelected : [])
            }
        }
        .padding(4)
        .modifier(GlassField(cornerRadius: 22))
    }
}

/// A new story or comic from her, wide, with the blue New dot.
struct FreshTile: View {
    let item: ShelfItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                switch item {
                case .book(let story):
                    BookCover.baseColor(story)
                        .overlay(alignment: .bottomLeading) {
                            Text(story.title.isEmpty ? "Untitled" : story.title)
                                .font(.system(size: 16, weight: .semibold, design: .serif))
                                .foregroundStyle(.white)
                                .lineLimit(3)
                                .padding(10)
                        }
                case .comic(let comic):
                    ShelfComicImage(comic: comic)
                        .overlay(alignment: .bottomLeading) {
                            Text(comic.title.isEmpty ? "Untitled" : comic.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .padding(10)
                                .shadow(radius: 4)
                        }
                }
            }
            .frame(width: 150, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Circle().fill(Color.blue).frame(width: 10, height: 10).padding(10)
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 150)
    }

    private var caption: String {
        switch item {
        case .book(let story): "After Dark · \(EroticLiterature.readingMinutes(story.wordCount)) min"
        case .comic(let comic): "Comic · \(comic.pages.count) page\(comic.pages.count == 1 ? "" : "s")"
        }
    }
}

/// One of his shelves: three little spines, the name and how many.
struct ShelfChip: View {
    let shelf: BookShelf
    let covers: [Color]
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                HStack(spacing: -4) {
                    ForEach(Array(covers.enumerated()), id: \.offset) { _, color in
                        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 16, height: 24)
                    }
                    if covers.isEmpty {
                        RoundedRectangle(cornerRadius: 2).stroke(.white.opacity(0.3)).frame(width: 16, height: 24)
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(shelf.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text("\(shelf.items.count) item\(shelf.items.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
            .background {
                if selected { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.2)) }
            }
            .modifier(GlassField(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A book in the grid: its cover, a thin progress bar and where he is.
struct ShelfBookCell: View {
    let story: LiteratureStory

    var body: some View {
        let progress = ShelfActions.progress(story)
        let isNew = story.source.isEmpty && story.lastOpenedAt == nil && BookProgress.state(story) == .unread
        VStack(alignment: .leading, spacing: 0) {
            BookCover(story: story)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4,
                                                  bottomTrailingRadius: 8, topTrailingRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 7, y: 4)
                .overlay(alignment: .topTrailing) {
                    if isNew { Circle().fill(Color.blue).frame(width: 9, height: 9).padding(8) }
                }
            ShelfProgressBar(fraction: progress.fraction, finished: progress.fraction >= 1, height: 3)
                .padding(.top, 8)
            Text(progress.label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }
}

/// A comic in the grid: its drawn cover, and New until he opens it.
struct ShelfComicCell: View {
    let comic: Comic

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShelfComicImage(comic: comic)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay(alignment: .bottomLeading) {
                    Text(comic.title.isEmpty ? "Untitled" : comic.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 7, y: 4)
                .overlay(alignment: .topTrailing) {
                    if comic.isNew { Circle().fill(Color.blue).frame(width: 9, height: 9).padding(8) }
                }
            if let job = ComicJobs.shared.progress[comic.id] {
                ShelfProgressBar(fraction: job.fraction, finished: false, height: 3).padding(.top, 8)
                Text(job.phase).font(.caption2).foregroundStyle(.secondary).lineLimit(1).padding(.top, 4)
            } else {
                Text(comic.isNew ? "New comic" : (ShelfItem.readable(comic) ? "Comic" : "Not drawn yet"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 11)
            }
        }
    }
}

/// A comic's cover picture (a small thumbnail, never a looping preview).
struct ShelfComicImage: View {
    let comic: Comic
    @State private var image: UIImage?

    private var fileName: String? { comic.coverFileName ?? comic.fileNames.first }

    var body: some View {
        Color(white: 0.14)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "rectangle.split.2x2").font(.title2).foregroundStyle(.secondary)
                }
            }
            .clipped()
            .task(id: fileName) {
                guard let fileName else { image = nil; return }
                image = await StudioThumbCache.thumbnail(fileName)
            }
    }
}

/// While she reads aloud: a glass bar with 15 s back, play or pause and 30 s forward. Tap it to open her
/// reading screen. Like the chat's small player, it shows no title.
struct ShelfPlayerBar: View {
    var body: some View {
        let reading = ReadAloudCenter.shared
        if reading.isActive {
            HStack(spacing: 4) {
                Button {
                    CallCenter.shared.showReading(context: nil)
                } label: {
                    HStack(spacing: 10) {
                        HerAvatar(size: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(reading.isPlaying ? "Reading to you" : "Paused")
                                .font(.subheadline.weight(.semibold))
                            Text(reading.status ?? "Tap to open")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Open the reading")
                Button { reading.skip(seconds: -ReadAlong.backSeconds) } label: {
                    Image(systemName: "gobackward.15").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Back 15 seconds")
                Button { reading.togglePause() } label: {
                    Image(systemName: reading.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .foregroundStyle(.black)
                        .frame(width: 44, height: 44)
                        .background(.white, in: Circle())
                }
                .accessibilityLabel(reading.isPlaying ? "Pause" : "Play")
                Button { reading.skip(seconds: ReadAlong.forwardSeconds) } label: {
                    Image(systemName: "goforward.30").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Forward 30 seconds")
            }
            .buttonStyle(.plain)
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .padding(.vertical, 8)
            .modifier(GlassField(cornerRadius: 28))
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        } else {
            ReadAloudBar()
        }
    }
}

/// The add flows, kept out of the shelf's body so it type-checks quickly.
struct ShelfSheets: ViewModifier {
    @Environment(\.modelContext) private var context
    @Binding var importing: Bool
    @Binding var pasting: Bool
    @Binding var addingLink: Bool
    @Binding var findingClassic: Bool
    @Binding var creating: Bool
    @Binding var newComic: Bool
    @Binding var importBusy: Bool
    @Binding var importNote: String?
    @Binding var reading: LiteratureStory?
    @Binding var editingComic: Comic?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $importing, allowedContentTypes: BookImporter.types) { result in
                guard case .success(let url) = result else { return }
                importBusy = true
                importNote = nil
                Task {
                    let outcome = await BookImporter.importFile(url, context: context)
                    importBusy = false
                    switch outcome {
                    case .saved(let story): reading = story
                    case .failed(let message): importNote = message
                    }
                }
            }
            .sheet(isPresented: $pasting) {
                PasteStoryView { story in
                    pasting = false
                    importNote = nil
                    reading = story
                }
            }
            .sheet(isPresented: $addingLink) {
                AddFromLinkView(onSaved: { story in
                    addingLink = false
                    importNote = nil
                    reading = story
                }, onComic: { _ in
                    addingLink = false
                    importNote = nil
                })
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
            .sheet(isPresented: $newComic) {
                NewComicSheet { comic in
                    newComic = false
                    editingComic = comic
                }
            }
    }
}

/// Tap a cover: the book's page. A big cover, Read and Read to me, "Where we left off" (she writes it only when
/// he taps), and his shelves, finished and delete.
struct BookPageView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    let story: LiteratureStory
    @State private var confirmDelete = false
    @State private var editing = false

    private var title: String { story.title.isEmpty ? "Untitled" : story.title }

    private var detailLine: String {
        var parts: [String] = []
        if !story.author.isEmpty { parts.append(story.author) }
        switch story.source {
        case "": parts.append("After Dark")
        case "gutenberg": parts.append("Gutenberg")
        case "pdf": parts.append("PDF")
        case "epub": parts.append("EPUB")
        case "pasted": parts.append("Pasted")
        case "web": parts.append("From the web")
        default: break
        }
        parts.append("\(EroticLiterature.readingMinutes(story.wordCount)) min")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let progress = ShelfActions.progress(story)
        let finished = BookProgress.state(story) == .finished
        ScrollView {
            VStack(spacing: 0) {
                BookCover(story: story)
                    .frame(width: 140)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6,
                                                      bottomTrailingRadius: 12, topTrailingRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.55), radius: 20, y: 12)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .padding(.top, 18)
                    .padding(.horizontal, 24)
                Text(detailLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
                actions(progress: progress, finished: finished)
                    .padding(.top, 18)
                HStack(spacing: 8) {
                    PreparedAudioLine(story: story)
                    Menu {
                        PrepareAudioMenu(story: story)
                    } label: {
                        Label("Audio", systemImage: "waveform.badge.plus").font(.footnote.weight(.semibold))
                    }
                }
                .padding(.top, 10)
                if BookProgress.state(story) == .reading {
                    LeftOffCard(story: story,
                                ask: { ShelfStore.shared.writeRecap(for: story, chat: chat, context: context,
                                                                     modelStore: modelStore, settings: settings) })
                        .padding(.top, 14)
                }
                rows(finished: finished)
                    .padding(.top, 12)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 110)
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) { ShelfPlayerBar() }
        .sheet(isPresented: $editing) { StoryEditSheet(story: story) {} }
        .confirmationDialog("Take this off her shelf?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                ShelfActions.delete(story, context: context)
                dismiss()
            }
        } message: {
            Text("It's deleted from Hope. This can't be undone.")
        }
    }

    private func actions(progress: (fraction: Double, label: String), finished: Bool) -> some View {
        HStack(spacing: 10) {
            NavigationLink {
                LiteratureReader(story: story)
            } label: {
                Text(progress.fraction > 0 && !finished ? "Read · \(progress.label)" : (finished ? "Read again" : "Read"))
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(.white, in: Capsule())
                    .foregroundStyle(.black)
            }
            Button {
                let reading = ReadAloudCenter.shared
                if reading.storyID == story.id { reading.togglePause() } else { reading.start(story) }
            } label: {
                Label(ReadAloudCenter.shared.storyID == story.id && ReadAloudCenter.shared.isPlaying ? "Pause" : "Read to me",
                      systemImage: "waveform")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .modifier(GlassField(cornerRadius: 25))
            }
        }
        .buttonStyle(.plain)
    }

    private func rows(finished: Bool) -> some View {
        VStack(spacing: 0) {
            if !ShelfStore.shared.shelves.isEmpty {
                Menu {
                    ShelfMenuItems(item: story.id)
                } label: {
                    BookPageRow(title: "Shelves", value: shelvesValue)
                }
                Divider().overlay(.white.opacity(0.08))
            }
            Button {
                BookProgress.mark(story, finished: !finished)
                try? context.save()
            } label: {
                BookPageRow(title: finished ? "Mark as not started" : "Mark as finished", value: nil)
            }
            Divider().overlay(.white.opacity(0.08))
            Button {
                editing = true
            } label: {
                BookPageRow(title: "Edit title and text", value: nil)
            }
            Divider().overlay(.white.opacity(0.08))
            Button {
                confirmDelete = true
            } label: {
                BookPageRow(title: "Delete", value: nil, destructive: true)
            }
        }
        .buttonStyle(.plain)
        .modifier(GlassField(cornerRadius: 20))
    }

    private var shelvesValue: String {
        let names = ShelfStore.shared.shelves.filter { $0.holds(story.id) }.map(\.name)
        return names.isEmpty ? "None" : names.joined(separator: ", ")
    }
}

/// The shelf toggles without the submenu around them (the book page's Shelves row).
struct ShelfMenuItems: View {
    let item: UUID

    var body: some View {
        ForEach(ShelfStore.shared.shelves) { held in
            Button {
                ShelfStore.shared.toggle(item, on: held.id)
            } label: {
                if held.holds(item) { Label(held.name, systemImage: "checkmark") } else { Text(held.name) }
            }
        }
    }
}

struct BookPageRow: View {
    let title: String
    let value: String?
    var destructive = false

    var body: some View {
        HStack {
            Text(title).foregroundStyle(destructive ? Color.red : Color.primary)
            Spacer()
            if let value { Text(value).foregroundStyle(.secondary).lineLimit(1) }
            if !destructive { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
    }
}

/// "Where we left off": her short recap of where he is, written only when he taps (it may wake her chat model).
struct LeftOffCard: View {
    let story: LiteratureStory
    let ask: () -> Void

    var body: some View {
        let store = ShelfStore.shared
        let recap = store.recap(for: story)
        let busy = store.recapping.contains(story.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HerAvatar(size: 22)
                Text("Where we left off").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
            }
            if let recap {
                Text(recap)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            } else if busy {
                Text("She's thinking back…").font(.subheadline).foregroundStyle(.secondary)
            } else {
                if let problem = store.recapProblem[story.id] {
                    Text(problem).font(.footnote).foregroundStyle(.secondary)
                }
                Button(action: ask) {
                    Text("Ask her where you left off")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                Text("She writes it only when you tap. If she isn't awake yet, this wakes her chat model.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(GlassField(cornerRadius: 20))
    }
}

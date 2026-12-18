import SwiftUI
import SwiftData
import NaturalLanguage
import HopeCore

/// Find (review 2, N8): one search over the chat, her photos, stories and books, comics, captioned
/// photos, Found and what she remembers. Words are matched on the phone (`Find` in HopeCore); messages
/// that share meaning but not words come from the sentence vectors already stored for recall, with
/// Apple's on-device sentence embedding for the query. No model of Hope's is loaded and nothing leaves
/// the phone. Her photo descriptions can match but are never shown: a photo shows only its picture and
/// her caption.
struct FindView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppNavigation.self) private var navigation
    let herName: String

    @State private var query = ""
    @State private var groups: [FindGroup] = []
    @State private var index: FindIndex?
    @State private var searching = false
    @State private var openStory: LiteratureStory?
    @State private var openComic: Comic?
    @State private var openCaption: UUID?
    @State private var openFound: FoundItem?

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section {
                        Text("Search messages, her photos, stories and books, comics, captioned photos, Found and what she remembers. It all stays on this phone.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else if groups.isEmpty, !searching {
                    ContentUnavailableView.search(text: query)
                }
                ForEach(groups) { group in
                    Section(group.kind.title) {
                        ForEach(group.hits.prefix(group.limit)) { hit in
                            Button { open(hit) } label: { FindRow(hit: hit, herName: herName) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find anything")
            .navigationTitle("Find")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { if index == nil { index = FindIndex.build(context: context) } }
            .task(id: query) { await search() }
            .navigationDestination(item: $openStory) { LiteratureReader(story: $0) }
            .navigationDestination(item: $openComic) { ComicEditor(comic: $0) }
            .fullScreenCover(item: Binding(get: { openCaption.map(FindID.init) }, set: { openCaption = $0?.id })) { start in
                CaptionPhotoPager(startID: start.id) { openCaption = nil }
            }
            .fullScreenCover(item: $openFound) { item in
                FoundMediaViewer(item: item, ids: [item.id], playback: .browse) { openFound = nil }
            }
        }
    }

    /// Waits a moment after typing stops, then matches words, then adds messages close in meaning.
    private func search() async {
        let terms = Find.terms(query)
        guard !terms.isEmpty else { groups = []; return }
        searching = true
        defer { searching = false }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        if index == nil { index = FindIndex.build(context: context) }
        guard let index else { return }
        var found = index.match(terms)
        groups = found
        // Meaning: only for messages the words didn't already find.
        let text = query
        let already = Set(found.first(where: { $0.kind == .messages })?.hits.map(\.id) ?? [])
        let vectors = index.vectors.filter { !already.contains($0.id) }
        let close = await Task.detached(priority: .userInitiated) { () -> [(UUID, Float)] in
            guard let embedder = NLEmbedding.sentenceEmbedding(for: .english),
                  let vector = embedder.vector(for: text) else { return [] }
            return Retrieval.top(12, for: vector.map(Float.init), in: vectors, threshold: Find.meaningThreshold)
        }.value
        guard !Task.isCancelled, !close.isEmpty else { return }
        let extra = close.compactMap { id, cosine in index.messageHit(id, score: Find.meaningScore(cosine: cosine), terms: terms) }
        if let at = found.firstIndex(where: { $0.kind == .messages }) {
            found[at].hits += extra
        } else {
            found.insert(FindGroup(kind: .messages, hits: extra), at: 0)
        }
        groups = found
    }

    private func open(_ hit: FindHit) {
        switch hit.target {
        case .message(let id):
            dismiss()
            navigation.showInChat(id)
        case .story(let id):
            openStory = (try? context.fetch(FetchDescriptor<LiteratureStory>(predicate: #Predicate { $0.id == id })))?.first
        case .comic(let id):
            openComic = (try? context.fetch(FetchDescriptor<Comic>(predicate: #Predicate { $0.id == id })))?.first
        case .caption(let id):
            openCaption = id
        case .found(let id):
            openFound = (try? context.fetch(FetchDescriptor<FoundItem>(predicate: #Predicate { $0.id == id })))?.first
        case .memory:
            break
        }
    }
}

private struct FindID: Identifiable { let id: UUID }

/// One result: what it is, the line to show, when, and where it opens.
struct FindHit: Identifiable {
    enum Target {
        case message(UUID), story(UUID), comic(UUID), caption(UUID), found(UUID), memory
    }
    let id: UUID
    let title: String
    let detail: String
    let date: Date
    let score: Int
    var fileName: String?
    var fromHim = false
    let target: Target
}

struct FindGroup: Identifiable {
    enum Kind: Int, CaseIterable {
        case messages, photos, stories, comics, captions, found, memories
        var title: String {
            switch self {
            case .messages: "Messages"
            case .photos: "Her photos"
            case .stories: "Stories and books"
            case .comics: "Comics"
            case .captions: "Captioned photos"
            case .found: "Found"
            case .memories: "What she remembers"
            }
        }
    }
    let kind: Kind
    var hits: [FindHit]
    var id: Int { kind.rawValue }
    /// The most shown per group, so one busy group doesn't push the rest off the screen.
    var limit: Int { kind == .messages ? 40 : 20 }
}

/// What can be searched, read once when Find opens (plain values, so matching never touches the store).
struct FindIndex {
    struct Entry {
        let id: UUID
        let fields: [String]
        let title: String
        let body: String
        let date: Date
        var fileName: String?
        var fromHim = false
        let kind: FindGroup.Kind
        let target: FindHit.Target
    }
    var entries: [Entry] = []
    var vectors: [Retrieval.Candidate] = []
    private var messages: [UUID: Entry] = [:]

    @MainActor
    static func build(context: ModelContext) -> FindIndex {
        var index = FindIndex()
        let chat = (try? context.fetch(FetchDescriptor<ChatMessage>(predicate: #Predicate { !$0.isSetup }))) ?? []
        for message in chat {
            let fromHim = message.role == .user
            if let picture = message.imageFileName, !fromHim {
                // Her photo: the description can match, but only the picture and her caption are shown.
                let caption = ImagePrompt.extractMarker(message.text).text
                index.entries.append(Entry(id: message.id, fields: [caption, message.imageRequest ?? ""], title: caption,
                                           body: "", date: message.createdAt, fileName: picture, kind: .photos,
                                           target: .message(message.id)))
            } else if !message.text.isEmpty, message.foundKindRaw == nil {
                let shown = fromHim ? message.text : ImagePrompt.extractMarker(message.text).text
                let entry = Entry(id: message.id, fields: [shown], title: shown, body: shown, date: message.createdAt,
                                  fromHim: fromHim, kind: .messages, target: .message(message.id))
                index.entries.append(entry)
                index.messages[message.id] = entry
                if let data = message.embeddingData {
                    index.vectors.append(Retrieval.Candidate(id: message.id, vector: Retrieval.decode(data)))
                }
            }
        }
        for story in (try? context.fetch(FetchDescriptor<LiteratureStory>())) ?? [] {
            index.entries.append(Entry(id: story.id, fields: [story.title, story.author, story.body],
                                       title: story.title.isEmpty ? "Story" : story.title, body: story.body,
                                       date: story.createdAt, kind: .stories, target: .story(story.id)))
        }
        for comic in (try? context.fetch(FetchDescriptor<Comic>())) ?? [] {
            index.entries.append(Entry(id: comic.id, fields: [comic.title, comic.premise], title: comic.title.isEmpty ? "Comic" : comic.title,
                                       body: comic.premise, date: comic.createdAt, fileName: comic.coverFileName,
                                       kind: .comics, target: .comic(comic.id)))
        }
        for photo in (try? context.fetch(FetchDescriptor<CaptionedPhoto>())) ?? [] {
            index.entries.append(Entry(id: photo.id, fields: [photo.caption], title: photo.caption, body: "",
                                       date: photo.createdAt, fileName: photo.fileName ?? photo.plainFileName,
                                       kind: .captions, target: .caption(photo.id)))
        }
        for item in (try? context.fetch(FetchDescriptor<FoundItem>())) ?? [] {
            let label = item.followLabel.map { "From \($0)" } ?? (item.sourceURL ?? "")
            index.entries.append(Entry(id: item.id, fields: [item.sourceURL ?? "", item.followLabel ?? ""], title: label,
                                       body: "", date: item.savedAt, fileName: item.kind == .video ? nil : item.fileName,
                                       kind: .found, target: .found(item.id)))
        }
        for fact in (try? context.fetch(FetchDescriptor<RememberedFact>())) ?? [] {
            index.entries.append(Entry(id: fact.id, fields: [fact.text], title: fact.text, body: "",
                                       date: fact.createdAt, kind: .memories, target: .memory))
        }
        return index
    }

    /// Word matches, grouped in a fixed order, best and then newest first.
    func match(_ terms: [String]) -> [FindGroup] {
        var byKind: [FindGroup.Kind: [FindHit]] = [:]
        for entry in entries {
            let score = entry.fields.map { Find.score($0, terms: terms) }.max() ?? 0
            guard score > 0 else { continue }
            byKind[entry.kind, default: []].append(hit(entry, score: score, terms: terms))
        }
        return FindGroup.Kind.allCases.compactMap { kind in
            guard let hits = byKind[kind], !hits.isEmpty else { return nil }
            return FindGroup(kind: kind, hits: hits.sorted { ($0.score, $0.date) > ($1.score, $1.date) })
        }
    }

    func messageHit(_ id: UUID, score: Int, terms: [String]) -> FindHit? {
        messages[id].map { hit($0, score: score, terms: terms) }
    }

    private func hit(_ entry: Entry, score: Int, terms: [String]) -> FindHit {
        let detail = entry.body.isEmpty ? "" : Find.snippet(entry.body, terms: terms)
        let title = entry.kind == .messages ? detail : entry.title
        return FindHit(id: entry.id, title: title.isEmpty ? entry.title : title,
                       detail: entry.kind == .messages ? "" : (entry.kind == .stories ? detail : ""),
                       date: entry.date, score: score, fileName: entry.fileName, fromHim: entry.fromHim,
                       target: entry.target)
    }
}

private struct FindRow: View {
    let hit: FindHit
    let herName: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let fileName = hit.fileName {
                StudioThumb(fileName: fileName)
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                if !hit.title.isEmpty {
                    Text(hit.title).lineLimit(3)
                }
                if !hit.detail.isEmpty {
                    Text(hit.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                }
                Text(meta).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var meta: String {
        let when = hit.date.formatted(date: .abbreviated, time: .omitted)
        if case .message = hit.target, hit.fileName == nil { return (hit.fromHim ? "You" : herName) + " · " + when }
        return when
    }
}

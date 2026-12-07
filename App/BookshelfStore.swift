import Foundation
import Observation
import SwiftData
import HopeCore

/// The shelf's own state on this phone: nightly reading minutes and goal, the shelves he names, and her
/// short lines about a book. Minutes and shelves are kept in UserDefaults (ids and numbers only, no text from
/// any book); her lines are kept in memory only and written again after a relaunch.
@MainActor
@Observable
final class ShelfStore {
    static let shared = ShelfStore()

    private static let logKey = "shelfReadingLog"
    private static let shelvesKey = "shelfShelves"
    private static let goalKey = "shelfNightlyGoal"

    private(set) var log: ReadingLog
    private(set) var shelves: [BookShelf]
    var goal: Int {
        didSet { UserDefaults.standard.set(goal, forKey: Self.goalKey) }
    }

    /// Her line for the "Pick up where you left off" card, by "book id-paragraph".
    private(set) var lines: [String: String] = [:]
    /// "Where we left off", by "book id-paragraph".
    private(set) var recaps: [String: String] = [:]
    /// Books whose recap she's writing now.
    private(set) var recapping: Set<UUID> = []
    /// Why the last recap didn't come.
    private(set) var recapProblem: [UUID: String] = [:]
    @ObservationIgnored private var lineTried: Set<String> = []

    private init() {
        let defaults = UserDefaults.standard
        log = (defaults.data(forKey: Self.logKey)).flatMap { try? JSONDecoder().decode(ReadingLog.self, from: $0) } ?? ReadingLog()
        shelves = (defaults.data(forKey: Self.shelvesKey)).flatMap { try? JSONDecoder().decode([BookShelf].self, from: $0) } ?? []
        let saved = defaults.integer(forKey: Self.goalKey)
        goal = ReadingLog.goals.contains(saved) ? saved : ReadingLog.defaultGoal
    }

    // MARK: Minutes

    /// Adds time spent reading (on the page, or listening to her read).
    func addReading(_ seconds: Double, at date: Date = Date()) {
        guard seconds > 1 else { return }
        log.add(seconds, at: date)
        if let data = try? JSONEncoder().encode(log) { UserDefaults.standard.set(data, forKey: Self.logKey) }
    }

    // MARK: Shelves

    @discardableResult
    func addShelf(named raw: String) -> BookShelf? {
        guard let name = BookShelf.cleanName(raw) else { return nil }
        let shelf = BookShelf(name: name)
        shelves.append(shelf)
        saveShelves()
        return shelf
    }

    func rename(_ id: UUID, to raw: String) {
        guard let name = BookShelf.cleanName(raw), let index = shelves.firstIndex(where: { $0.id == id }) else { return }
        shelves[index].name = name
        saveShelves()
    }

    func removeShelf(_ id: UUID) {
        shelves.removeAll { $0.id == id }
        saveShelves()
    }

    func toggle(_ item: UUID, on shelf: UUID) {
        guard let index = shelves.firstIndex(where: { $0.id == shelf }) else { return }
        shelves[index].toggle(item)
        saveShelves()
    }

    /// Takes a deleted book or comic off every shelf.
    func forget(_ item: UUID) {
        var changed = false
        for index in shelves.indices where shelves[index].holds(item) {
            shelves[index].toggle(item)
            changed = true
        }
        if changed { saveShelves() }
    }

    private func saveShelves() {
        if let data = try? JSONEncoder().encode(shelves) { UserDefaults.standard.set(data, forKey: Self.shelvesKey) }
    }

    // MARK: Her lines

    static func key(_ story: LiteratureStory) -> String { "\(story.id)-\(story.readParagraph)" }

    func line(for story: LiteratureStory) -> String? { lines[Self.key(story)] }
    func recap(for story: LiteratureStory) -> String? { recaps[Self.key(story)] }

    /// The end of what he's read, about 120 words (`LibraryImport.passage` leaves out anything the adult-only
    /// rule flags).
    static func passage(_ story: LiteratureStory) -> String {
        let paragraphs = StoryLayout.blocks(story.body, title: story.title).compactMap { block -> String? in
            if case .paragraph(let text) = block { return text }
            return nil
        }
        return LibraryImport.passage(paragraphs: paragraphs, upTo: story.readParagraph)
    }

    /// Her one line for the card, only when her chat model is already loaded (never a warm-up, never on a hot
    /// phone or beside her voice); tried once per spot in the book per launch.
    func writeLineIfWarm(for story: LiteratureStory, chat: ChatController, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        let key = Self.key(story)
        guard lines[key] == nil, !lineTried.contains(key) else { return }
        lineTried.insert(key)
        let instruction = ShelfPrompts.nudge(title: story.title, author: story.author, passage: Self.passage(story))
        Task {
            guard let text = await chat.shelfText(instruction: instruction, maxTokens: 70, onlyIfWarm: true, context: context,
                                                  modelStore: modelStore, settings: settings),
                  let clean = ShelfPrompts.clean(text, maxCharacters: 160) else { return }
            lines[key] = clean
        }
    }

    /// "Where we left off", only when he taps it (may wake her chat model).
    func writeRecap(for story: LiteratureStory, chat: ChatController, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        let key = Self.key(story)
        let id = story.id
        guard !recapping.contains(id) else { return }
        recapping.insert(id)
        recapProblem[id] = nil
        let instruction = ShelfPrompts.recap(title: story.title, author: story.author, passage: Self.passage(story))
        Task {
            let text = await chat.shelfText(instruction: instruction, maxTokens: 160, onlyIfWarm: false, context: context,
                                            modelStore: modelStore, settings: settings)
            recapping.remove(id)
            if let text, let clean = ShelfPrompts.clean(text) {
                recaps[key] = clean
            } else {
                recapProblem[id] = chat.shelfProblem ?? "She couldn't write it just now. Try again in a moment."
            }
        }
    }
}

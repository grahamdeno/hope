import Foundation
import SwiftData
import HopeCore

/// "Draw tonight" (the default for a new comic): the comic is saved now and nothing runs, so the
/// phone stays cool during the day. When he starts Night mode on the charger, each waiting comic is
/// written and drawn there, one after another, the usual way (`ComicJobs.makeFromPrompt`).
@MainActor
enum TonightComics {
    private static let key = "tonightComics"

    /// Waiting comic ids, with their page counts.
    static var waiting: [UUID: Int] {
        let raw = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }

    static var count: Int { waiting.count }

    static func add(_ id: UUID, pageCount: Int) {
        var raw = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        raw[id.uuidString] = pageCount
        UserDefaults.standard.set(raw, forKey: key)
    }

    static func remove(_ id: UUID) {
        var raw = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        raw[id.uuidString] = nil
        UserDefaults.standard.set(raw, forKey: key)
    }

    static func isWaiting(_ id: UUID) -> Bool { waiting[id] != nil }

    /// Comics already started since Hope opened. One that fails isn't started again and again in the
    /// same night; after iOS closes Hope the list is empty again, so the comic carries on from there.
    private static var tried: Set<UUID> = []

    /// Waiting comics not yet started since Hope opened (Night mode stays up while there are any).
    static var untriedCount: Int { waiting.keys.filter { !tried.contains($0) }.count }

    /// Starts the next waiting comic, oldest first, ONE at a time: two comics at once swapped her chat
    /// and photo models under each other all night. A comic stays on the list until it's fully
    /// written and drawn, so one cut short (Hope closed by iOS part-way) picks up from the page it
    /// reached instead of being dropped. A comic that was deleted, or is already done, leaves the list.
    /// True when one started.
    @discardableResult
    static func startNext(herName: String, chat: ChatController, context: ModelContext,
                          modelStore: ModelStore, settings: AppSettings) -> Bool {
        guard !ComicJobs.shared.anyRunning else { return false }
        let all = waiting
        var comics: [(Comic, Int)] = []
        for (id, pages) in all where !tried.contains(id) {
            var fetch = FetchDescriptor<Comic>(predicate: #Predicate { $0.id == id })
            fetch.fetchLimit = 1
            guard let comic = try? context.fetch(fetch).first else { remove(id); continue }
            comics.append((comic, pages))
        }
        for (comic, pages) in comics.sorted(by: { $0.0.createdAt < $1.0.createdAt }) {
            tried.insert(comic.id)
            if comic.pages.isEmpty {
                guard let prompt = comic.storyPrompt, !prompt.isEmpty else { remove(comic.id); continue }
                ComicJobs.shared.makeFromPrompt(comic, prompt: prompt, pageCount: pages, herName: herName,
                                                chat: chat, context: context, modelStore: modelStore, settings: settings)
            } else {
                guard ComicNext.action(pages: comic.pages, coverDrawn: comic.coverFileName != nil) != .nothing else {
                    remove(comic.id)
                    continue
                }
                EngineLog.add("comic: carrying on a comic saved for tonight from where it stopped")
                ComicJobs.shared.writeMissing(comic, herName: herName, chat: chat, context: context,
                                              modelStore: modelStore, settings: settings)
            }
            if ComicJobs.shared.isRunning(comicID: comic.id) { return true }
        }
        return false
    }

    /// A comic job ended: a saved-for-tonight comic that is now fully written and drawn leaves the list.
    static func jobEnded(_ comic: Comic) {
        guard isWaiting(comic.id),
              ComicNext.action(pages: comic.pages, coverDrawn: comic.coverFileName != nil) == .nothing else { return }
        remove(comic.id)
    }
}

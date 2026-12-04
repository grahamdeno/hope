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

    /// Starts every waiting comic (Night mode just started). A comic that was deleted is dropped.
    static func startAll(herName: String, chat: ChatController, context: ModelContext,
                         modelStore: ModelStore, settings: AppSettings) {
        for (id, pages) in waiting {
            remove(id)
            var fetch = FetchDescriptor<Comic>(predicate: #Predicate { $0.id == id })
            fetch.fetchLimit = 1
            guard let comic = try? context.fetch(fetch).first, let prompt = comic.storyPrompt, comic.pages.isEmpty else { continue }
            ComicJobs.shared.makeFromPrompt(comic, prompt: prompt, pageCount: pages, herName: herName,
                                            chat: chat, context: context, modelStore: modelStore, settings: settings)
        }
    }
}

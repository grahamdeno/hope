import Foundation
import Observation
import SwiftData
import HopeCore

/// "Write tonight": a story is saved now and nothing runs, so the phone stays cool during the day.
/// When he starts Night mode on the charger, each waiting story is written there, one after
/// another, on the Jobs board (Night mode's heat and battery pauses apply). Finished ones show as
/// "Written overnight" in her library in the morning. No notification (Hope posts none).
/// The waiting list is one file in Application Support/Hope with complete file protection.
@MainActor
@Observable
final class TonightStories {
    static let shared = TonightStories()

    private(set) var waiting: [TonightStory] = []
    /// Stories written overnight he hasn't opened the library to see yet.
    private(set) var newOvernight: Int = UserDefaults.standard.integer(forKey: "storiesNewOvernight") {
        didSet { UserDefaults.standard.set(newOvernight, forKey: "storiesNewOvernight") }
    }
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var current: (id: UUID, task: Task<Void, Never>)?

    private var fileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Hope", directoryHint: .isDirectory)
            .appending(path: "TonightStories.json")
    }

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([TonightStory].self, from: data) {
            waiting = saved
        }
    }

    var count: Int { waiting.count }

    func add(_ story: TonightStory) {
        waiting.append(story)
        persist()
    }

    func remove(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        persist()
    }

    func seenOvernight() { newOvernight = 0 }

    /// Night mode just started: writes every waiting story, one after another.
    func startAll(chat: ChatController, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard runner == nil, !waiting.isEmpty else { return }
        let jobs = waiting
        for job in jobs {
            JobCenter.shared.track(job.id, kind: .story, title: "Story",
                                   cancel: { [weak self] in self?.cancelled(job.id) })
        }
        runner = Task { @MainActor [weak self] in
            defer { self?.runner = nil }
            for job in jobs {
                guard let self, !Task.isCancelled else { return }
                guard self.waiting.contains(where: { $0.id == job.id }) else { continue }
                let task = Task { @MainActor in
                    await self.write(job, chat: chat, context: context, modelStore: modelStore, settings: settings)
                }
                self.current = (job.id, task)
                await task.value
                self.current = nil
            }
        }
    }

    private var cancelledIDs: Set<UUID> = []

    private func cancelled(_ id: UUID) {
        cancelledIDs.insert(id)
        remove(id)
        if current?.id == id { current?.task.cancel() }
    }

    private func write(_ job: TonightStory, chat: ChatController, context: ModelContext,
                       modelStore: ModelStore, settings: AppSettings) async {
        let id = job.id
        do {
            guard FeatureFlags.eroticLiteratureOn else { throw StoryProblem.unavailable }
            let written = try await JobCenter.$current.withValue(id) {
                try await chat.writeStory(request: job.request, brief: job.brief, minutes: job.minutes,
                                          choices: job.choices, modelStore: modelStore, settings: settings)
            }
            guard !cancelledIDs.contains(id) else { return }
            let story = LiteratureStory(title: written.title, request: job.request, body: written.body)
            context.insert(story)
            try context.save()
            if let run = written.run { StoryRunStore.shared.set(run, for: story.id) }
            if let recipe = job.recipe { StoryCategoryStore.shared.remember(recipe) }
            remove(id)
            newOvernight += 1
            JobCenter.shared.finish(id, .done)
        } catch {
            guard !cancelledIDs.contains(id) else { return }
            // Tried again the next night, then dropped.
            if let i = waiting.firstIndex(where: { $0.id == id }) {
                waiting[i].tries += 1
                if waiting[i].tries >= TonightStory.maxTries { waiting.remove(at: i) }
                persist()
            }
            JobCenter.shared.finish(id, .failed, reason: error.localizedDescription)
        }
    }

    private func persist() {
        do {
            let folder = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(waiting)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        } catch {
            EngineLog.add("tonight stories not saved: \(error)")
        }
    }
}

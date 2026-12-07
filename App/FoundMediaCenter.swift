import Foundation
import Observation
import SwiftData
import UIKit
import HopeCore

/// Links and files he sends to Hope (the Share sheet, or a link in the chat), one at a time: each is
/// fetched on the phone (`FoundMediaFetch`) and kept quietly in Hope's private storage as a `FoundItem`
/// (`FoundLibrary`). Nothing is posted in the chat when it is saved: only a small "Saved" note shows
/// while Hope is open (no notification). She shows them later, one at a time, on her own timing. The
/// Share extension only leaves a small record (and the file, when he shared a file) in the App Group
/// inbox; it is moved into the app and deleted from there as soon as the app opens. Nothing is written
/// to Photos, iCloud or Files, and nothing is uploaded.
///
/// It is also the one queue for stories and comics he adds to her library (Library > Add from link, or Share > Hope >
/// Add to her library; `LibraryLinkImport`). He can leave the screen or Hope: each job asks for background time
/// (`BackgroundRender`, the same as his photos), the queue is saved on the phone (`LinkQueue`), and a job iOS stops
/// runs again from the start when he's back. Nothing is saved half done.
@MainActor
@Observable
final class FoundMediaCenter {
    static let shared = FoundMediaCenter()

    enum Job {
        case link(URL)
        /// A shared file, already moved into Hope's own temporary folder.
        case file(URL)
        /// A story or comic for her shelf (Add from link, or Share > Hope > Add to her library), with the page Safari
        /// showed him when it handed one over (already moved into Hope's own temporary folder).
        case story(URL, page: URL?)
    }

    /// A job in the queue, and how many times it was stopped before finishing.
    struct Entry {
        var id = UUID()
        var job: Job
        var tries = 0
    }

    /// What one run of a job came to.
    enum Step { case done, interrupted }

    /// What she's doing with it right now ("Opening that link…"), for the line above the composer.
    private(set) var working: String?
    /// Why the last one didn't work, until he dismisses it.
    private(set) var failure: String?
    /// A small, quiet confirmation ("Saved") for a couple of seconds after something is kept.
    private(set) var savedNote: String?
    private var noteTask: Task<Void, Never>?
    private var queue: [Entry] = []
    private var current: Entry?
    private var running = false
    private var runner: Task<Void, Never>?
    private var restored = false
    /// How many library jobs are waiting or running (for the shelf's line).
    var libraryJobs: Int {
        ([current].compactMap { $0 } + queue).filter { if case .story = $0.job { return true } else { return false } }.count
    }

    func dismissFailure() { failure = nil }

    /// A shared page with no photo, GIF or video in it goes here instead of failing, when "Read links I
    /// send" is on (the chat sets this; `LinkReader` fetches that one page for her to talk about).
    var onPage: ((URL) -> Void)?

    /// A link he pasted in the chat (he confirmed anyone in it is an adult).
    /// A link already in Found, or already waiting to be fetched, is not fetched again.
    func grab(_ link: URL, context: ModelContext) {
        guard known(link, context: context) == nil else {
            noteAlready()
            return
        }
        queue.append(Entry(job: .link(link)))
        persist()
        run(context: context)
    }

    /// Library > Add from link: a story or comic for her shelf, fetched in the queue so he can leave.
    func addToLibrary(_ link: URL, context: ModelContext) {
        restore()
        queue.append(Entry(job: .story(link, page: nil)))
        persist()
        note("Adding it to her library…")
        run(context: context)
    }

    enum Known { case saved(FoundItem), waiting }

    /// Whether this link (by `FoundLinkKey`) is saved already or queued now.
    func known(_ link: URL, context: ModelContext) -> Known? {
        if let item = FoundLibrary.existing(for: link, in: context) { return .saved(item) }
        let key = FoundLinkKey.key(link)
        let waiting = ([current].compactMap { $0 } + queue).contains { entry in
            if case .link(let other) = entry.job { return FoundLinkKey.key(other) == key }
            return false
        }
        return waiting ? .waiting : nil
    }

    private func noteAlready() { note("Already in Found") }

    /// A short note under the chat (for example after the duplicate cleanup).
    func note(_ text: String) {
        savedNote = text
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.savedNote = nil
        }
    }

    /// What the Share extension left in the inbox, oldest first.
    /// Also called when he's back: jobs saved from before (stopped by iOS, or Hope closed) carry on.
    func checkInbox(context: ModelContext) {
        restore()
        let jobs = Self.takeInbox()
        queue.append(contentsOf: jobs.map { Entry(job: $0) })
        persist()
        guard !queue.isEmpty else { return }
        run(context: context)
    }

    // MARK: The saved queue

    private static let savedKey = "linkQueue"

    /// Once per launch: the jobs saved by an earlier run go first.
    private func restore() {
        guard !restored else { return }
        restored = true
        let folder = FoundMediaFetch.tempDirectory
        let saved: [Entry] = LinkQueue.decode(UserDefaults.standard.data(forKey: Self.savedKey)).compactMap { record in
            switch record.kind {
            case .found:
                guard let url = record.link.flatMap(ImageImport.link) else { return nil }
                return Entry(id: record.id, job: .link(url), tries: record.tries)
            case .file:
                guard let name = record.file else { return nil }
                let url = folder.appending(path: name)
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return Entry(id: record.id, job: .file(url), tries: record.tries)
            case .library:
                guard let url = record.link.flatMap(LinkPage.readableURL) else { return nil }
                let page = record.page.map { folder.appending(path: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                return Entry(id: record.id, job: .story(url, page: page), tries: record.tries)
            }
        }
        let known = Set(queue.map(\.id))
        queue.insert(contentsOf: saved.filter { !known.contains($0.id) }, at: 0)
    }

    private func persist() {
        let records = ([current].compactMap { $0 } + queue).map { entry -> LinkQueue.Record in
            switch entry.job {
            case .link(let url): LinkQueue.Record(id: entry.id, kind: .found, link: url.absoluteString, tries: entry.tries)
            case .file(let url): LinkQueue.Record(id: entry.id, kind: .file, file: url.lastPathComponent, tries: entry.tries)
            case .story(let url, let page):
                LinkQueue.Record(id: entry.id, kind: .library, link: url.absoluteString, page: page?.lastPathComponent, tries: entry.tries)
            }
        }
        if records.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.savedKey)
        } else {
            UserDefaults.standard.set(LinkQueue.encode(records), forKey: Self.savedKey)
        }
    }

    /// The job's files go once it is finished or given up.
    private func cleanUp(_ job: Job) {
        switch job {
        case .file(let url): try? FileManager.default.removeItem(at: url)
        case .story(_, let page?): try? FileManager.default.removeItem(at: page)
        default: break
        }
    }

    private func noteSaved(_ count: Int) {
        savedNote = count > 1 ? "Saved \(count)" : "Saved"
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.savedNote = nil
        }
    }

    private func run(context: ModelContext) {
        guard !running else { return }
        running = true
        failure = nil
        runner = Task { @MainActor in
            while !self.queue.isEmpty {
                var entry = self.queue.removeFirst()
                self.current = entry
                self.persist()
                // Background time for this job, as for his photos; when it runs out the job stops and waits.
                let ticket = UUID()
                BackgroundRender.shared.begin(job: ticket, work: .download, seed: nil) { [weak self] in
                    self?.runner?.cancel()
                }
                let step = await self.process(entry.job, context: context)
                BackgroundRender.shared.end(job: ticket, produced: step == .done)
                self.current = nil
                if step == .interrupted {
                    entry.tries += 1
                    if entry.tries >= LinkQueue.maxTries {
                        self.cleanUp(entry.job)
                        self.failure = "Hope gave up on a link after several tries. Add it again to retry."
                    } else {
                        // Runs again when he's back (or the next time the queue starts).
                        self.queue.insert(entry, at: 0)
                        if UIApplication.shared.applicationState == .active, !Task.isCancelled {
                            self.failure = "Lost the connection. Hope will try that link again next time you open it."
                        }
                    }
                    self.persist()
                    break
                }
                self.cleanUp(entry.job)
                self.persist()
                if Task.isCancelled { break }
            }
            self.working = nil
            self.running = false
            self.runner = nil
        }
    }

    private func process(_ job: Job, context: ModelContext) async -> Step {
        do {
            var saved: [FoundMediaFetch.Saved] = []
            var source: String?
            switch job {
            case .link(let url):
                // Shared again from another app (the inbox), or pasted twice before the first finished.
                if FoundLibrary.existing(for: url, in: context) != nil {
                    noteAlready()
                    return .done
                }
                source = url.absoluteString
                working = "Opening that link…"
                switch try await FoundMediaFetch.resolve(url) {
                case .picture(let data):
                    working = "Saving it…"
                    let one = try await Task.detached(priority: .userInitiated) { try FoundMediaFetch.savePicture(data) }.value
                    saved = [one]
                case .items(let items):
                    var lastError: Error?
                    for (index, item) in items.enumerated() {
                        working = items.count > 1 ? "Saving \(index + 1) of \(items.count)…"
                            : item.kind == .video ? (item.playsAsGIF ? "Making the GIF…" : "Saving the video…") : "Saving it…"
                        do {
                            let one = try await FoundMediaFetch.save(item)
                            saved.append(one)
                        } catch {
                            lastError = error
                        }
                    }
                    if Task.isCancelled || (saved.count < items.count && lastError.map(LinkQueue.isTransient) == true) {
                        // Stopped part way: nothing half kept; it runs again when he's back.
                        for one in saved { try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: one.fileName)) }
                        throw CancellationError()
                    }
                    if saved.isEmpty { throw lastError ?? FoundMedia.Failure.noMedia }
                }
            case .story(let url, let page):
                let html = page.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                working = "Opening the page…"
                let outcome = await LibraryLinkImport.run(url, sharedHTML: html, context: context) { [weak self] line in
                    self?.working = line
                }
                working = nil
                switch outcome {
                case .story(let story): note("Added to her library: " + (story.title.isEmpty ? "a story" : story.title))
                case .comic(let comic): note("Added to her library: " + (comic.title.isEmpty ? "a comic" : comic.title))
                case .failed(let message): failure = message
                case .interrupted: return .interrupted
                }
                return .done
            case .file(let file):
                working = "Saving it…"
                let one = try await FoundMediaFetch.saveShared(file: file)
                saved = [one]
            }
            working = nil
            FoundLibrary.shared.add(saved, source: source, context: context)
            noteSaved(saved.count)
            return .done
        } catch {
            working = nil
            if Task.isCancelled || LinkQueue.isTransient(error) { return .interrupted }
            if case .link(let url) = job, LinkReader.enabled, let onPage,
               let reason = error as? FoundMedia.Failure, reason == .noMedia || reason == .notMedia {
                onPage(url)
                return .done
            }
            failure = "Couldn't get that one. " + error.localizedDescription
            return .done
        }
    }

    /// Moves every record (and its file) out of the App Group inbox into Hope's own storage and
    /// deletes them there. A record without his adult confirmation is dropped with its file, and a
    /// file left without a record for more than an hour is removed, so nothing lingers in the
    /// shared container.
    nonisolated static func takeInbox() -> [Job] {
        let fm = FileManager.default
        guard let group = fm.containerURL(forSecurityApplicationGroupIdentifier: ShareInbox.appGroup) else { return [] }
        let inbox = group.appending(path: ShareInbox.folder, directoryHint: .isDirectory)
        guard let names = try? fm.contentsOfDirectory(atPath: inbox.path), !names.isEmpty else { return [] }
        var jobs: [(at: Double, job: Job)] = []
        var claimed: Set<String> = []
        for name in names where name.hasSuffix(".json") {
            let record = inbox.appending(path: name)
            claimed.insert(name)
            defer { try? fm.removeItem(at: record) }
            guard let data = try? Data(contentsOf: record), let item = ShareInbox.decode(data) else { continue }
            if item.isStory, let link = item.link.flatMap(LinkPage.readableURL) {
                var local: URL?
                if let page = item.page {
                    claimed.insert(page)
                    let shared = inbox.appending(path: page)
                    let target = FoundMediaFetch.tempDirectory.appending(path: "\(UUID().uuidString).html")
                    if (try? fm.moveItem(at: shared, to: target)) != nil { local = target } else { try? fm.removeItem(at: shared) }
                }
                jobs.append((at: item.createdAt, job: Job.story(link, page: local)))
                continue
            }
            if let file = item.file {
                claimed.insert(file)
                let shared = inbox.appending(path: file)
                let ext = shared.pathExtension.isEmpty ? "bin" : shared.pathExtension.lowercased()
                let local = FoundMediaFetch.tempDirectory.appending(path: "\(UUID().uuidString).\(ext)")
                if (try? fm.moveItem(at: shared, to: local)) != nil {
                    jobs.append((at: item.createdAt, job: Job.file(local)))
                } else {
                    try? fm.removeItem(at: shared)
                }
            } else if let link = item.link.flatMap(ImageImport.link) {
                jobs.append((at: item.createdAt, job: Job.link(link)))
            }
        }
        let hourAgo = Date().addingTimeInterval(-3600)
        for name in names where !claimed.contains(name) {
            let url = inbox.appending(path: name)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < hourAgo { try? fm.removeItem(at: url) }
        }
        return jobs.sorted { $0.at < $1.at }.map(\.job)
    }
}

import Foundation
import Observation
import SwiftData
import HopeCore

/// Links and files he sends to Hope (the Share sheet, or a link in the chat), one at a time: each is
/// fetched on the phone (`FoundMediaFetch`) and kept quietly in Hope's private storage as a `FoundItem`
/// (`FoundLibrary`). Nothing is posted in the chat when it is saved: only a small "Saved" note shows
/// while Hope is open (no notification). She shows them later, one at a time, on her own timing. The
/// Share extension only leaves a small record (and the file, when he shared a file) in the App Group
/// inbox; it is moved into the app and deleted from there as soon as the app opens. Nothing is written
/// to Photos, iCloud or Files, and nothing is uploaded.
@MainActor
@Observable
final class FoundMediaCenter {
    static let shared = FoundMediaCenter()

    enum Job {
        case link(URL)
        /// A shared file, already moved into Hope's own temporary folder.
        case file(URL)
        /// Share > Hope > Add to her library: a story or comic for her shelf, with the page Safari showed him when it
        /// handed one over (already moved into Hope's own temporary folder).
        case story(URL, page: URL?)
    }

    /// What she's doing with it right now ("Opening that link…"), for the line above the composer.
    private(set) var working: String?
    /// Why the last one didn't work, until he dismisses it.
    private(set) var failure: String?
    /// A small, quiet confirmation ("Saved") for a couple of seconds after something is kept.
    private(set) var savedNote: String?
    private var noteTask: Task<Void, Never>?
    private var queue: [Job] = []
    private var running = false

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
        queue.append(.link(link))
        run(context: context)
    }

    enum Known { case saved(FoundItem), waiting }

    /// Whether this link (by `FoundLinkKey`) is saved already or queued now.
    func known(_ link: URL, context: ModelContext) -> Known? {
        if let item = FoundLibrary.existing(for: link, in: context) { return .saved(item) }
        let key = FoundLinkKey.key(link)
        let waiting = queue.contains { job in
            if case .link(let other) = job { return FoundLinkKey.key(other) == key }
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
    func checkInbox(context: ModelContext) {
        let jobs = Self.takeInbox()
        guard !jobs.isEmpty else { return }
        queue.append(contentsOf: jobs)
        run(context: context)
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
        Task { @MainActor in
            while !self.queue.isEmpty {
                let job = self.queue.removeFirst()
                await self.process(job, context: context)
            }
            self.working = nil
            self.running = false
        }
    }

    private func process(_ job: Job, context: ModelContext) async {
        do {
            var saved: [FoundMediaFetch.Saved] = []
            var source: String?
            switch job {
            case .link(let url):
                // Shared again from another app (the inbox), or pasted twice before the first finished.
                if FoundLibrary.existing(for: url, in: context) != nil {
                    noteAlready()
                    return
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
                    if saved.isEmpty { throw lastError ?? FoundMedia.Failure.noMedia }
                }
            case .story(let url, let page):
                let html = page.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                if let page { try? FileManager.default.removeItem(at: page) }
                working = "Opening the page…"
                let outcome = await LibraryLinkImport.run(url, sharedHTML: html, context: context) { [weak self] line in
                    self?.working = line
                }
                working = nil
                switch outcome {
                case .story, .comic: note("Added to her library")
                case .failed(let message): failure = message
                }
                return
            case .file(let file):
                working = "Saving it…"
                do {
                    let one = try await FoundMediaFetch.saveShared(file: file)
                    saved = [one]
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    throw error
                }
                try? FileManager.default.removeItem(at: file)
            }
            working = nil
            FoundLibrary.shared.add(saved, source: source, context: context)
            noteSaved(saved.count)
        } catch {
            working = nil
            if case .link(let url) = job, LinkReader.enabled, let onPage,
               let reason = error as? FoundMedia.Failure, reason == .noMedia || reason == .notMedia {
                onPage(url)
                return
            }
            failure = "Couldn't get that one. " + error.localizedDescription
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

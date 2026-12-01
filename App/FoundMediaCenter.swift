import Foundation
import Observation
import SwiftData
import HopeCore

/// Links and files he sends to Hope (the Share sheet, or a link in the chat), one at a time: each is
/// fetched on the phone (`FoundMediaFetch`), kept in Hope's private storage, and posted by her in the
/// chat (`ChatController.postFound`). The Share extension only leaves a small record (and the file,
/// when he shared a file) in the App Group inbox; it is moved into the app and deleted from there as
/// soon as the app opens. Nothing is written to Photos, iCloud or Files, and nothing is uploaded.
@MainActor
@Observable
final class FoundMediaCenter {
    static let shared = FoundMediaCenter()

    enum Job {
        case link(URL)
        /// A shared file, already moved into Hope's own temporary folder.
        case file(URL)
    }

    /// What she's doing with it right now ("Opening that link…"), for the line above the composer.
    private(set) var working: String?
    /// Why the last one didn't work, until he dismisses it.
    private(set) var failure: String?
    private var queue: [Job] = []
    private var running = false

    func dismissFailure() { failure = nil }

    /// A link he pasted in the chat (he confirmed anyone in it is an adult).
    func grab(_ link: URL, chat: ChatController, context: ModelContext) {
        queue.append(.link(link))
        run(chat: chat, context: context)
    }

    /// What the Share extension left in the inbox, oldest first.
    func checkInbox(chat: ChatController, context: ModelContext) {
        let jobs = Self.takeInbox()
        guard !jobs.isEmpty else { return }
        queue.append(contentsOf: jobs)
        run(chat: chat, context: context)
    }

    private func run(chat: ChatController, context: ModelContext) {
        guard !running else { return }
        running = true
        failure = nil
        Task { @MainActor in
            while !self.queue.isEmpty {
                let job = self.queue.removeFirst()
                await self.process(job, chat: chat, context: context)
            }
            self.working = nil
            self.running = false
        }
    }

    private func process(_ job: Job, chat: ChatController, context: ModelContext) async {
        do {
            var saved: [FoundMediaFetch.Saved] = []
            var source: String?
            switch job {
            case .link(let url):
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
            await chat.postFound(saved, source: source, context: context)
        } catch {
            working = nil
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
            if let file = item.file {
                claimed.insert(file)
                let shared = inbox.appending(path: file)
                guard item.adultConfirmed else {
                    try? fm.removeItem(at: shared)
                    continue
                }
                let ext = shared.pathExtension.isEmpty ? "bin" : shared.pathExtension.lowercased()
                let local = FoundMediaFetch.tempDirectory.appending(path: "\(UUID().uuidString).\(ext)")
                if (try? fm.moveItem(at: shared, to: local)) != nil {
                    jobs.append((at: item.createdAt, job: Job.file(local)))
                } else {
                    try? fm.removeItem(at: shared)
                }
            } else if item.adultConfirmed, let link = item.link.flatMap(ImageImport.link) {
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

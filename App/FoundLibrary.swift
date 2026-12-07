import Foundation
import Observation
import SwiftData
import HopeCore

/// Everything he has sent to Hope, kept quietly (`FoundItem`), and her pacing of it: she shows one
/// at a time as her own message in the chat, on a shuffle that never repeats an item until all of them
/// have been shown once (`FoundShuffle` in HopeCore), no more often than the Settings frequency says
/// (`FoundPacing`), only while Hope is open and she is free. The Found gallery shows all of it, shown or
/// not. Nothing here leaves the phone, and deleting from the gallery removes the file.
@MainActor
@Observable
final class FoundLibrary {
    static let shared = FoundLibrary()

    /// The Settings choice (`FoundFrequency`), kept in UserDefaults.
    nonisolated static let frequencyKey = "foundFrequency"
    private static let migratedKey = "foundLibraryMigrated1"
    private static let migratedHisKey = "foundLibraryMigratedHisPhotos1"

    static var frequency: FoundFrequency {
        FoundFrequency(stored: UserDefaults.standard.string(forKey: frequencyKey))
    }

    enum Outcome { case shared, nothingSaved, notFree, notDue }

    /// One thing deleted from the gallery, kept for a few seconds so Undo can bring it back: the row,
    /// its file (moved into Hope's temporary folder, not read into memory) and her posts of it.
    struct Removed {
        struct Post {
            var id: UUID
            var text: String
            var createdAt: Date
            var hearted: Bool
        }
        var record: FoundRecord
        var kind: FoundMedia.Kind
        var fileName: String
        var sourceURL: String?
        var hasAudio: Bool
        var trashedFile: URL
        var posts: [Post]
    }

    private(set) var removed: Removed?
    private var removedTask: Task<Void, Never>?
    private var sharing = false

    private init() {
        // Anything left from a deletion whose Undo window ended with the app closed.
        try? FileManager.default.removeItem(at: Self.trashDirectory)
    }

    private static var trashDirectory: URL {
        FileManager.default.temporaryDirectory.appending(path: "found-trash", directoryHint: .isDirectory)
    }

    // MARK: Saving and the move from the old way

    /// Items that the first link-grab build already posted in the chat become rows that count as shown
    /// once (in the first cycle). Runs once; safe to run again (each file gets one row).
    static func migrateIfNeeded(context: ModelContext) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migratedKey) else { return }
        let posts = (try? context.fetch(FetchDescriptor<ChatMessage>(
            predicate: #Predicate { $0.foundKindRaw != nil },
            sortBy: [SortDescriptor(\.createdAt)]
        ))) ?? []
        var known = Set(all(in: context).map(\.fileName))
        for post in posts {
            guard let name = post.foundFileName, let kind = post.foundKind, !known.contains(name),
                  FileManager.default.fileExists(atPath: Storage.imagesDirectory.appending(path: name).path) else { continue }
            let item = FoundItem(kind: kind, fileName: name, sourceURL: post.foundSourceURL, hasAudio: post.foundHasAudio, savedAt: post.createdAt)
            item.apply(.alreadyPosted(at: post.createdAt))
            context.insert(item)
            known.insert(name)
        }
        do {
            try context.save()
            defaults.set(true, forKey: migratedKey)
        } catch {
            // Try again next time; nothing was lost.
        }
    }

    /// A photo he sent her in the chat that passed her adult check becomes a row of its own, with a
    /// private copy of the file (so the chat and the gallery don't depend on each other). One row per
    /// message. Returns whether a row was added; does not save.
    @discardableResult
    private static func importHisPhoto(_ message: ChatMessage, known: inout Set<UUID>, context: ModelContext) -> Bool {
        guard message.role == .user, let name = message.attachmentFileName, message.attachmentDescription != nil,
              !known.contains(message.id) else { return false }
        let source = Storage.imagesDirectory.appending(path: name)
        guard FileManager.default.fileExists(atPath: source.path) else { return false }
        let copyName = "found-\(UUID().uuidString).\(source.pathExtension.isEmpty ? "jpg" : source.pathExtension)"
        let destination = Storage.imagesDirectory.appending(path: copyName)
        guard (try? FileManager.default.copyItem(at: source, to: destination)) != nil else { return false }
        Storage.protect(destination)
        let item = FoundItem(kind: .image, fileName: copyName, sourceURL: nil, hasAudio: false, savedAt: message.createdAt)
        item.fromHim = true
        item.originMessageID = message.id
        context.insert(item)
        known.insert(message.id)
        return true
    }

    /// Photos he sent in the chat before this existed: every one that passed her adult check (so it has
    /// her hidden description) and whose file is still there. They have never been shown by the shuffle,
    /// so they start unshown. Runs once; safe to run again (one row per message).
    static func migrateHisPhotosIfNeeded(context: ModelContext) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migratedHisKey) else { return }
        let mine = ChatRole.user.rawValue
        let messages = (try? context.fetch(FetchDescriptor<ChatMessage>(
            predicate: #Predicate { $0.roleRaw == mine && $0.attachmentFileName != nil },
            sortBy: [SortDescriptor(\.createdAt)]
        ))) ?? []
        var known = Set(all(in: context).compactMap(\.originMessageID))
        for message in messages { importHisPhoto(message, known: &known, context: context) }
        do {
            try context.save()
            defaults.set(true, forKey: migratedHisKey)
        } catch {
            // Try again next time; nothing was lost.
        }
    }

    /// A photo he just sent (after her adult check passed): keep a private copy in the Found gallery.
    func addHisPhoto(of message: ChatMessage, context: ModelContext) {
        Self.migrateHisPhotosIfNeeded(context: context)
        var known = Set(Self.all(in: context).compactMap(\.originMessageID))
        if Self.importHisPhoto(message, known: &known, context: context) { try? context.save() }
    }

    /// He deleted that photo from the chat: its copy, and her posts of the copy, go too.
    func removeCopies(ofMessage id: UUID, context: ModelContext) {
        let copies = Self.all(in: context).filter { $0.originMessageID == id }
        guard !copies.isEmpty else { return }
        let names = Set(copies.map(\.fileName))
        let posts = ((try? context.fetch(FetchDescriptor<ChatMessage>(predicate: #Predicate { $0.foundKindRaw != nil }))) ?? [])
            .filter { names.contains($0.foundFileName ?? "") }
        for post in posts { context.delete(post) }
        for copy in copies {
            try? FileManager.default.removeItem(at: copy.url)
            context.delete(copy)
        }
        try? context.save()
    }

    /// Both one-time imports (links posted before, photos he sent before). Cheap once they have run.
    static func migrateAll(context: ModelContext) {
        migrateIfNeeded(context: context)
        migrateHisPhotosIfNeeded(context: context)
    }

    static func all(in context: ModelContext) -> [FoundItem] {
        (try? context.fetch(FetchDescriptor<FoundItem>(sortBy: [SortDescriptor(\.savedAt)]))) ?? []
    }

    /// The item already saved from this link (same post or file, whatever tracking bits or host
    /// form the link has), if any.
    static func existing(for link: URL, in context: ModelContext) -> FoundItem? {
        let key = FoundLinkKey.key(link)
        return all(in: context).last { item in
            item.sourceURL.flatMap(FoundLinkKey.key) == key
        }
    }

    /// Keeps what was just fetched. It stays quiet: no message in the chat and no notification.
    func add(_ saved: [FoundMediaFetch.Saved], source: String?, context: ModelContext) {
        Self.migrateAll(context: context)
        let now = Date()
        for (index, one) in saved.enumerated() {
            context.insert(FoundItem(kind: one.kind, fileName: one.fileName, sourceURL: source, hasAudio: one.hasAudio,
                                     savedAt: now.addingTimeInterval(Double(index) * 0.01)))
        }
        try? context.save()
    }

    /// A clip pulled from a creator or tag he follows: kept quietly like a link he shared, muted by
    /// default (his choice per video still sticks), with the source's label.
    func addFollowed(_ saved: FoundMediaFetch.Saved, source: String, label: String, context: ModelContext) {
        Self.migrateAll(context: context)
        let item = FoundItem(kind: saved.kind, fileName: saved.fileName, sourceURL: source, hasAudio: saved.hasAudio)
        item.followLabel = label
        item.muted = saved.kind == .video
        context.insert(item)
        try? context.save()
    }

    // MARK: Showing one

    /// Shows one item in the chat. With `onlyIfDue` (her own timing) it does nothing until the
    /// Settings frequency, the quiet time after a save and the one-item rule say so; "Show me one now"
    /// passes false. Never starts while she is writing, drawing, waking up or fetching.
    @discardableResult
    func share(chat: ChatController, context: ModelContext, onlyIfDue: Bool) async -> Outcome {
        guard !sharing, chat.isFreeForFound, FoundMediaCenter.shared.working == nil else { return .notFree }
        Self.migrateAll(context: context)
        var items = Self.all(in: context)
        let gone = items.filter { !FileManager.default.fileExists(atPath: $0.url.path) }
        if !gone.isEmpty {
            let goneIDs = Set(gone.map(\.id))
            for row in gone { context.delete(row) }
            try? context.save()
            items.removeAll { goneIDs.contains($0.id) }
        }
        guard !items.isEmpty else { return .nothingSaved }
        let records = items.map(\.record)
        if onlyIfDue, !FoundPacing.isDue(frequency: Self.frequency, records: records, now: Date()) { return .notDue }
        guard let pick = FoundShuffle.pick(from: records, random: Int.random(in: 0..<1_000_000)),
              let item = items.first(where: { $0.id == pick.id }) else { return .nothingSaved }
        // Plain values: the row can be deleted from the gallery while she is writing her line.
        let id = item.id
        let fromHim = item.fromHim
        sharing = true
        defer { sharing = false }
        let posted = await chat.postFound(kind: item.kindRaw, fileName: item.fileName, source: item.sourceURL,
                                          hasAudio: item.hasAudio, fromHim: fromHim, context: context)
        guard posted else { return .notFree }
        if let row = Self.all(in: context).first(where: { $0.id == id }) {
            var record = row.record
            record.markShown(pick, at: Date())
            row.apply(record)
            try? context.save()
        }
        return .shared
    }

    // MARK: Deleting from the gallery

    /// Removes newer saves of a link already in Found (same `FoundLinkKey`), keeping the oldest.
    /// Only the duplicate rows and their files go. Her chat posts of a duplicate are pointed at the
    /// kept copy, and what she has shown carries over, so nothing in the chat breaks. Returns how many.
    @discardableResult
    func removeDuplicates(context: ModelContext) -> Int {
        finishRemoval()
        let items = Self.all(in: context)
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pairs = FoundLinkKey.duplicates(items.map { .init(id: $0.id, source: $0.sourceURL, savedAt: $0.savedAt) })
        guard !pairs.isEmpty else { return 0 }
        let posts = (try? context.fetch(FetchDescriptor<ChatMessage>(predicate: #Predicate { $0.foundKindRaw != nil }))) ?? []
        var count = 0
        for pair in pairs {
            guard let gone = byID[pair.remove], let kept = byID[pair.keep], gone.fileName != kept.fileName else { continue }
            for post in posts where post.foundFileName == gone.fileName {
                post.foundFileName = kept.fileName
                post.foundKindRaw = kept.kind.rawValue
                post.foundHasAudio = kept.hasAudio
            }
            kept.shownCount += gone.shownCount
            kept.shownInCycle = max(kept.shownInCycle, gone.shownInCycle)
            if let last = gone.lastShownAt, last > (kept.lastShownAt ?? .distantPast) { kept.lastShownAt = last }
            try? FileManager.default.removeItem(at: gone.url)
            context.delete(gone)
            count += 1
        }
        try? context.save()
        return count
    }

    /// Once, on the first launch of the build that added duplicate checks.
    func removeDuplicatesOnce(context: ModelContext) -> Int {
        let flag = "foundDuplicatesCleaned1"
        guard !UserDefaults.standard.bool(forKey: flag) else { return 0 }
        UserDefaults.standard.set(true, forKey: flag)
        return removeDuplicates(context: context)
    }

    /// Deletes the item, its file and her posts of it. Undo works for about five seconds.
    func delete(_ item: FoundItem, context: ModelContext) {
        finishRemoval()
        let fm = FileManager.default
        let name = item.fileName
        let source = item.url
        let trash = Self.trashDirectory.appending(path: name)
        try? fm.createDirectory(at: Self.trashDirectory, withIntermediateDirectories: true,
                                attributes: [.protectionKey: FileProtectionType.complete])
        let moved = (try? fm.moveItem(at: source, to: trash)) != nil
        if !moved { try? fm.removeItem(at: source) }
        let posts = ((try? context.fetch(FetchDescriptor<ChatMessage>(predicate: #Predicate { $0.foundKindRaw != nil }))) ?? [])
            .filter { $0.foundFileName == name }
        let snapshot = Removed(
            record: item.record, kind: item.kind, fileName: name, sourceURL: item.sourceURL, hasAudio: item.hasAudio,
            trashedFile: trash,
            posts: posts.map { .init(id: $0.id, text: $0.text, createdAt: $0.createdAt, hearted: $0.hearted) }
        )
        for post in posts { context.delete(post) }
        context.delete(item)
        try? context.save()
        guard moved else { return }
        removed = snapshot
        removedTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.finishRemoval()
        }
    }

    func undoDelete(context: ModelContext) {
        guard let r = removed else { return }
        removed = nil
        removedTask?.cancel()
        let destination = Storage.imagesDirectory.appending(path: r.fileName)
        guard (try? FileManager.default.moveItem(at: r.trashedFile, to: destination)) != nil else { return }
        let item = FoundItem(kind: r.kind, fileName: r.fileName, sourceURL: r.sourceURL, hasAudio: r.hasAudio, savedAt: r.record.savedAt)
        item.id = r.record.id
        item.apply(r.record)
        context.insert(item)
        for post in r.posts {
            let message = ChatMessage(role: .assistant, text: post.text, createdAt: post.createdAt)
            message.id = post.id
            message.hearted = post.hearted
            message.foundKindRaw = r.kind.rawValue
            message.foundFileName = r.fileName
            message.foundSourceURL = r.sourceURL
            message.foundHasAudio = r.hasAudio
            context.insert(message)
        }
        try? context.save()
    }

    /// Makes the last deletion permanent (the Undo window ended, or another delete started).
    func finishRemoval() {
        removedTask?.cancel()
        removedTask = nil
        if let r = removed { try? FileManager.default.removeItem(at: r.trashedFile) }
        removed = nil
    }
}

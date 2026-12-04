import Foundation
import HopeCore

/// Remembers which prepared (specialized) copies in Library/Caches each photo model folder made,
/// so the cleanup above never removes one that the square, portrait or landscape pack, or the
/// model kept for Switch back, still uses. Without it, switching shape or model could mean
/// another multi-minute prepare. Stored in UserDefaults with paths relative to the container.
enum SpecializationRecord {
    private static let key = "specializationLedger.v1"
    private static let lock = NSLock()

    private static var caches: URL { URL.cachesDirectory }
    private static var home: URL { URL.homeDirectory }

    /// The prepared copies in the cache right now. Taken just before a picture draws.
    static func snapshot() -> [String: Int64] {
        CacheHygiene.snapshot(caches: caches)
    }

    /// After a picture of `folder` (finished or stopped): the copies that appeared belong to it.
    /// Returns how many new prepared copies appeared (0 means the model was already prepared).
    @discardableResult
    static func record(folder: URL, before: [String: Int64]) -> Int {
        let after = CacheHygiene.snapshot(caches: caches)
        let appeared = after.keys.filter { before[$0] == nil }.count
        guard let relativeFolder = SpecializationLedger.relative(folder, to: home) else { return appeared }
        lock.lock(); defer { lock.unlock() }
        var ledger = load()
        ledger.record(folder: relativeFolder, before: before, after: after)
        save(ledger)
        return appeared
    }

    /// Copies that an installed folder still uses. Folders and copies that are gone are forgotten.
    static func protectedRoots() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        var ledger = load()
        let folderExists = { (relative: String) in FileManager.default.fileExists(atPath: home.appending(path: relative).path) }
        let rootExists = { (relative: String) in FileManager.default.fileExists(atPath: caches.appending(path: relative).path) }
        ledger.forget(folderExists: folderExists, rootExists: rootExists)
        save(ledger)
        return ledger.protectedRoots(folderExists: folderExists)
    }

    // MARK: Prepared for this app build and iOS version (change 2)

    private static let stampKey = "preparedStamps.v1"
    private static let attemptKey = "prepareAttempts.v1"

    /// The app build and iOS version. An app update or an iOS update can drop iOS's prepared copies.
    static var currentStamp: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return build + "|" + ProcessInfo.processInfo.operatingSystemVersionString
    }

    /// A picture of `folder` finished on this app build and iOS version.
    static func markPrepared(folder: URL) {
        guard let relative = SpecializationLedger.relative(folder, to: home) else { return }
        lock.lock(); defer { lock.unlock() }
        var stamps = UserDefaults.standard.dictionary(forKey: stampKey) as? [String: String] ?? [:]
        stamps[relative] = currentStamp
        UserDefaults.standard.set(stamps, forKey: stampKey)
    }

    /// Whether `folder` likely needs the long prepare again: no picture finished with it on this app
    /// build and iOS version, or its recorded prepared copies are gone (Clear caches, low storage),
    /// and Night mode hasn't already tried it on this build.
    static func needsPrepare(folder: URL) -> Bool {
        guard let relative = SpecializationLedger.relative(folder, to: home) else { return false }
        lock.lock(); defer { lock.unlock() }
        let stamp = currentStamp
        let attempts = UserDefaults.standard.dictionary(forKey: attemptKey) as? [String: String] ?? [:]
        if attempts[relative] == stamp { return false }
        let stamps = UserDefaults.standard.dictionary(forKey: stampKey) as? [String: String] ?? [:]
        if stamps[relative] != stamp { return true }
        let recorded = load().entries[relative] ?? [:]
        return !recorded.keys.contains { FileManager.default.fileExists(atPath: caches.appending(path: $0).path) }
    }

    /// Whether a picture of `folder` finished on this app build and iOS version and its recorded
    /// prepared copies are still there. False means its next load may be the long prepare.
    static func isPrepared(folder: URL) -> Bool {
        guard let relative = SpecializationLedger.relative(folder, to: home) else { return false }
        lock.lock(); defer { lock.unlock() }
        let stamps = UserDefaults.standard.dictionary(forKey: stampKey) as? [String: String] ?? [:]
        guard stamps[relative] == currentStamp else { return false }
        let recorded = load().entries[relative] ?? [:]
        return recorded.keys.contains { FileManager.default.fileExists(atPath: caches.appending(path: $0).path) }
    }

    /// Night mode tried to prepare `folder` on this build, so it doesn't try again every minute if it fails.
    static func notePrepareAttempt(folder: URL) {
        guard let relative = SpecializationLedger.relative(folder, to: home) else { return }
        lock.lock(); defer { lock.unlock() }
        var attempts = UserDefaults.standard.dictionary(forKey: attemptKey) as? [String: String] ?? [:]
        attempts[relative] = currentStamp
        UserDefaults.standard.set(attempts, forKey: attemptKey)
    }

    private static func load() -> SpecializationLedger {
        guard let data = UserDefaults.standard.data(forKey: key),
              let ledger = try? JSONDecoder().decode(SpecializationLedger.self, from: data) else { return SpecializationLedger() }
        return ledger
    }

    private static func save(_ ledger: SpecializationLedger) {
        guard let data = try? JSONEncoder().encode(ledger) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

/// When a picture's first step came, so the engine log can say how long the photo model took to
/// get ready. Marked from the draw's progress callback on the picture queue.
final class FirstStepClock: @unchecked Sendable {
    private let lock = NSLock()
    private var first: Date?

    func mark() {
        lock.lock(); defer { lock.unlock() }
        if first == nil { first = Date() }
    }

    var firstStep: Date? {
        lock.lock(); defer { lock.unlock() }
        return first
    }
}

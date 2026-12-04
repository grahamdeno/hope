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

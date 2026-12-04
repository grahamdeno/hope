import Foundation

/// What the picture engine did, newest last, kept on this phone only (Settings > Models > Advanced).
/// It records only kinds of events and labels ("a chat photo", "Release picture model"), never a
/// prompt, a caption or anything she or he wrote, so it is safe to copy and send for a diagnosis.
enum EngineLog {
    private static let key = "engineLog"
    private static let limit = 300
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String]?

    static func add(_ event: String) {
        let stamp = Date().formatted(.dateTime.hour().minute().second())
        lock.withLock {
            var lines = cache ?? (UserDefaults.standard.stringArray(forKey: key) ?? [])
            lines.append("\(stamp)  \(event)")
            if lines.count > limit { lines.removeFirst(lines.count - limit) }
            cache = lines
            UserDefaults.standard.set(lines, forKey: key)
        }
    }

    static var lines: [String] {
        lock.withLock { cache ?? (UserDefaults.standard.stringArray(forKey: key) ?? []) }
    }

    static func clear() {
        lock.withLock {
            cache = []
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// "attempt 4" style tag for a holder, or empty.
    static func tag(_ owner: UUID?, _ attempt: Int?) -> String {
        var parts: [String] = []
        if let owner { parts.append("id " + String(owner.uuidString.prefix(4))) }
        if let attempt { parts.append("try \(attempt)") }
        return parts.isEmpty ? "" : " (" + parts.joined(separator: ", ") + ")"
    }
}


import Foundation

/// Which books her read-aloud audio is made for, and in what order (Graham, 2026-12-07: he never
/// knows what he'll listen to, so her whole library is prepared on the charger): books he's in the
/// middle of first (most recently opened first), then the newest, up to a storage limit.
public enum AudioPrepPlan {
    /// The storage limit he starts with (adjustable in Settings > Her voice).
    public static let defaultCap: Int64 = 1_000_000_000
    /// The choices for the limit.
    public static let caps: [Int64] = [500_000_000, 1_000_000_000, 2_000_000_000, 5_000_000_000]
    /// Speech-quality AAC at 40 kbps, plus a little for the files themselves.
    public static let bytesPerSecond: Double = 5_200

    public struct Item: Equatable, Sendable {
        public var id: UUID
        public var createdAt: Date
        public var readParagraph: Int
        public var lastOpenedAt: Date?

        public init(id: UUID, createdAt: Date, readParagraph: Int, lastOpenedAt: Date?) {
            self.id = id
            self.createdAt = createdAt
            self.readParagraph = readParagraph
            self.lastOpenedAt = lastOpenedAt
        }
    }

    /// What the planner needs of one story (copied out of the store while it's open).
    public struct Snapshot: Sendable {
        public var id: UUID
        public var title: String
        public var body: String
        public var readParagraph: Int

        public init(id: UUID, title: String, body: String, readParagraph: Int) {
            self.id = id
            self.title = title
            self.body = body
            self.readParagraph = readParagraph
        }
    }

    /// Books in progress (most recently opened first), then the rest, newest first.
    public static func order(_ items: [Item]) -> [UUID] {
        let reading = items.filter { $0.readParagraph > 0 }
            .sorted { ($0.lastOpenedAt ?? $0.createdAt) > ($1.lastOpenedAt ?? $1.createdAt) }
        let rest = items.filter { $0.readParagraph <= 0 }.sorted { $0.createdAt > $1.createdAt }
        return (reading + rest).map(\.id)
    }

    /// About how many bytes the prepared audio of `lines` takes.
    public static func estimatedBytes(_ lines: [ReadingScript.Line], speed: Float = 1) -> Int64 {
        let seconds = lines.reduce(0.0) { $0 + ReadAloudPlan.estimatedSeconds($1.text, speed: speed) }
        return Int64(seconds * bytesPerSecond)
    }

    /// "1 GB" for the limit picker.
    public static func capLabel(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? "\(bytes / 1_000_000_000) GB" : "\(bytes / 1_000_000) MB"
    }
}

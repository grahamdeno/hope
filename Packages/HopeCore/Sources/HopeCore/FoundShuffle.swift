import Foundation

/// What the pacing needs to know about one saved item (a link or file he sent to Hope). The app keeps
/// these on its `FoundItem` rows; this is the plain value the picker works on.
public struct FoundRecord: Equatable, Sendable {
    public var id: UUID
    public var savedAt: Date
    /// How many times she has shown it to him in the chat.
    public var shownCount: Int
    /// The shuffle cycle she last showed it in; 0 when she never has.
    public var shownInCycle: Int
    public var lastShownAt: Date?

    public init(id: UUID = UUID(), savedAt: Date, shownCount: Int = 0, shownInCycle: Int = 0, lastShownAt: Date? = nil) {
        self.id = id
        self.savedAt = savedAt
        self.shownCount = shownCount
        self.shownInCycle = shownInCycle
        self.lastShownAt = lastShownAt
    }

    /// An item the old way already posted in the chat: shown once, in the first cycle.
    public static func alreadyPosted(id: UUID = UUID(), at date: Date) -> FoundRecord {
        FoundRecord(id: id, savedAt: date, shownCount: 1, shownInCycle: 1, lastShownAt: date)
    }

    public mutating func markShown(_ pick: FoundShuffle.Pick, at date: Date) {
        shownCount += 1
        shownInCycle = pick.cycle
        lastShownAt = date
    }
}

/// Which saved item she shows next: a shuffle that never repeats an item until every item has been
/// shown once in the current cycle, then starts a new cycle.
///
/// The cycle is just a number kept per item (`shownInCycle`). The current cycle is the highest number
/// any item has (at least 1). An item is still waiting in it when its own number is lower, which is
/// also true for an item saved later (0). When nothing is waiting, the next pick opens a new cycle,
/// and it leaves out the item shown last so the same one never shows twice in a row.
public enum FoundShuffle {
    public struct Pick: Equatable, Sendable {
        public var id: UUID
        /// The cycle this showing belongs to; store it on the item with `markShown`.
        public var cycle: Int
    }

    public static func currentCycle(_ records: [FoundRecord]) -> Int {
        max(1, records.map(\.shownInCycle).max() ?? 1)
    }

    /// Items not yet shown in the current cycle.
    public static func waiting(_ records: [FoundRecord]) -> [FoundRecord] {
        let cycle = currentCycle(records)
        return records.filter { $0.shownInCycle < cycle }
    }

    /// `random` is any integer (negative is fine); the same value gives the same pick, for tests.
    public static func pick(from records: [FoundRecord], random: Int) -> Pick? {
        guard !records.isEmpty else { return nil }
        let cycle = currentCycle(records)
        var pool = records.filter { $0.shownInCycle < cycle }
        var chosenCycle = cycle
        if pool.isEmpty {
            chosenCycle = cycle + 1
            pool = records
            if pool.count > 1, let last = records.filter({ $0.lastShownAt != nil }).max(by: { $0.lastShownAt! < $1.lastShownAt! }) {
                pool.removeAll { $0.id == last.id }
            }
        }
        // A fixed order, so the same random number always lands on the same item.
        pool.sort { ($0.savedAt, $0.id.uuidString) < ($1.savedAt, $1.id.uuidString) }
        let index = ((random % pool.count) + pool.count) % pool.count
        return Pick(id: pool[index].id, cycle: chosenCycle)
    }
}

/// How often she shows one: at most one per gap, only when Hope is open, and never right after he saved
/// something (so a link he just sent doesn't come straight back at him).
public enum FoundFrequency: String, CaseIterable, Sendable {
    case off, rarely, sometimes, often

    public static let `default`: FoundFrequency = .sometimes

    public var title: String {
        switch self {
        case .off: "Off"
        case .rarely: "Rarely"
        case .sometimes: "Sometimes"
        case .often: "Often"
        }
    }

    /// The least time between two showings; nil when she shows none on her own.
    public var minimumGap: TimeInterval? {
        switch self {
        case .off: nil
        case .rarely: 12 * 3600
        case .sometimes: 3 * 3600
        case .often: 3600
        }
    }

    public init(stored: String?) {
        self = stored.flatMap(FoundFrequency.init(rawValue:)) ?? .default
    }
}

public enum FoundPacing {
    /// No showing for this long after he saves anything.
    public static let quietAfterSave: TimeInterval = 30 * 60
    /// After Hope opens or comes back, she waits this long before showing one.
    public static let settleAfterOpening: TimeInterval = 20

    /// True when she may show one now on her own. "Show me one now" doesn't ask this.
    public static func isDue(frequency: FoundFrequency, records: [FoundRecord], now: Date) -> Bool {
        guard let gap = frequency.minimumGap, let first = records.first else { return false }
        // A single item she has already shown isn't shown again on her own.
        if records.count == 1, first.shownCount > 0 { return false }
        if let lastSave = records.map(\.savedAt).max(), now.timeIntervalSince(lastSave) < quietAfterSave { return false }
        if let lastShown = records.compactMap(\.lastShownAt).max(), now.timeIntervalSince(lastShown) < gap { return false }
        return true
    }
}

import Foundation

/// The rest of what she can notice, each behind its own switch in What she notices: his Focus, where he
/// is (home, work, out, traveling), his health today, what he's listening to and his reminders.
/// All of it is read on the phone; none of it is sent anywhere.
extension WorldContext {
    /// A Focus he set up with Hope's Focus filter (iOS Settings > Focus > a Focus > Add Filter > Hope).
    public enum FocusKind: String, Sendable, Codable, CaseIterable {
        case work, sleep, driving, personal, other

        public var label: String {
            switch self {
            case .work: "Work"
            case .sleep: "Sleep"
            case .driving: "Driving"
            case .personal: "Personal"
            case .other: "Other"
            }
        }
    }

    /// Whether her own messages (She writes first) wait until the Focus ends.
    public static func holdsInitiative(_ focus: FocusKind?) -> Bool {
        switch focus {
        case .work, .sleep, .driving: true
        case .personal, .other, nil: false
        }
    }

    public static func focusLine(_ focus: FocusKind?) -> String? {
        switch focus {
        case nil: nil
        case .work: "He's in his Work focus: keep replies short and don't start new topics."
        case .sleep: "He has his Sleep focus on: if he writes, keep it soft and brief."
        case .driving: "He's driving: one short line, nothing he has to read twice."
        case .personal: "He has his Personal focus on."
        case .other: "He has a Focus on: keep replies short."
        }
    }

    public enum Place: String, Sendable, Codable { case home, work, out, traveling }

    /// Beyond this from home he's traveling, not just out.
    public static let travelDistance: Double = 50_000
    /// Within this of a saved place he's there.
    public static let placeRadius: Double = 400

    /// Which kind of place he's at, from distances (metres) to his saved home and work. Nil when nothing is saved.
    public static func place(distanceToHome: Double?, distanceToWork: Double?) -> Place? {
        if let home = distanceToHome, home <= placeRadius { return .home }
        if let work = distanceToWork, work <= placeRadius { return .work }
        if let home = distanceToHome { return home >= travelDistance ? .traveling : .out }
        if distanceToWork != nil { return .out }
        return nil
    }

    public static func placeLine(_ place: Place?) -> String? {
        switch place {
        case nil: nil
        case .home: "He's at home."
        case .work: "He's at work."
        case .out: "He's out, not at home."
        case .traveling: "He's traveling, far from home."
        }
    }

    public struct Workout: Sendable, Equatable {
        public var name: String
        public var minutes: Int
        public init(name: String, minutes: Int) {
            self.name = name
            self.minutes = minutes
        }
    }

    /// Total time covered by the intervals, counting overlaps once (watch and phone both record sleep).
    public static func mergedDuration(_ intervals: [DateInterval]) -> TimeInterval {
        let sorted = intervals.sorted { $0.start < $1.start }
        var total: TimeInterval = 0
        var current: DateInterval?
        for interval in sorted {
            if let c = current, interval.start <= c.end {
                current = DateInterval(start: c.start, end: max(c.end, interval.end))
            } else {
                if let c = current { total += c.duration }
                current = interval
            }
        }
        if let c = current { total += c.duration }
        return total
    }

    /// "His health: slept 6 h 40 m last night; 4,210 steps today; a 35-minute run."
    public static func healthLine(sleep: TimeInterval?, steps: Int?, workouts: [Workout]) -> String? {
        var parts: [String] = []
        if let sleep, sleep >= 30 * 60 {
            let minutes = Int((sleep / 60).rounded())
            parts.append("slept \(minutes / 60) h \(minutes % 60) m last night")
        }
        if let steps, steps > 0 { parts.append("\(grouped(steps)) steps today") }
        for workout in workouts.prefix(2) where workout.minutes > 0 {
            parts.append("a \(workout.minutes)-minute \(clean(workout.name).lowercased())")
        }
        guard !parts.isEmpty else { return nil }
        return "His health: " + parts.joined(separator: "; ") + "."
    }

    /// "He's listening to Song by Artist."
    public static func nowPlayingLine(title: String?, artist: String?) -> String? {
        let song = clean(title ?? "")
        guard !song.isEmpty else { return nil }
        let by = clean(artist ?? "")
        return "He's listening to " + song + (by.isEmpty ? "" : " by " + by) + "."
    }

    /// "His reminders due today: A; B." Blocked titles dropped, family ones too while intimate.
    public static func remindersLine(_ titles: [String], intimate: Bool) -> String? {
        let items = titles
            .filter { !ChildrenGuard.blocksText($0) && !(intimate && ChildrenGuard.mentionsFamilyInText($0)) }
            .map(clean)
            .filter { !$0.isEmpty }
            .prefix(maxEvents)
        guard !items.isEmpty else { return nil }
        return "His reminders due today: " + items.joined(separator: "; ") + "."
    }

    /// The lines in priority order (how she should act first), with the hint first. Empty when there is nothing.
    public static func noteLines(_ parts: [String?]) -> [String] {
        let lines = parts.compactMap { $0 }
        guard !lines.isEmpty else { return [] }
        return [hint] + lines
    }

    static func grouped(_ n: Int) -> String {
        let s = String(n)
        var out = ""
        for (i, ch) in s.reversed().enumerated() {
            if i > 0, i % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return String(out.reversed())
    }
}

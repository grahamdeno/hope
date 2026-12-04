import Foundation

/// Playing the Found gallery straight through full screen: shuffled (every item once, starting with
/// the one he tapped) or in order (from the first item). Each item plays once, then the next one opens;
/// the viewer closes after the last.
public enum FoundPlayback: Equatable, Sendable {
    /// Swipe by hand; nothing advances on its own.
    case browse
    case shuffle
    case inOrder

    /// The order to play in. Shuffle starts with `start` (when it is in the list), then every other
    /// item once in random order. In order plays the list as given, from `start` onward.
    public static func order<G: RandomNumberGenerator>(_ ids: [UUID], start: UUID?, mode: FoundPlayback,
                                                       using generator: inout G) -> [UUID] {
        switch mode {
        case .browse:
            return ids
        case .shuffle:
            guard let start, ids.contains(start) else { return ids.shuffled(using: &generator) }
            return [start] + ids.filter { $0 != start }.shuffled(using: &generator)
        case .inOrder:
            guard let start, let at = ids.firstIndex(of: start) else { return ids }
            return Array(ids[at...])
        }
    }

    public static func order(_ ids: [UUID], start: UUID?, mode: FoundPlayback) -> [UUID] {
        var generator = SystemRandomNumberGenerator()
        return order(ids, start: start, mode: mode, using: &generator)
    }

    /// Seconds a picture stays up before the next item.
    public static let pictureSeconds: Double = 5
    /// A GIF plays once through, and at least this long, so a very short one is still seen.
    public static let gifMinimumSeconds: Double = 3

    public static func gifSeconds(duration: Double) -> Double {
        max(duration.isFinite ? duration : 0, gifMinimumSeconds)
    }
}

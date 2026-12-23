/// How long her chat model usually takes to wake on this phone (design review 2, N3): the last few real
/// loads, kept as plain numbers, and the line the wait card shows.
public enum LoadHistory {
    /// UserDefaults key for the recent load times in seconds.
    public static let key = "chatLoadSeconds"
    /// How many recent loads count.
    public static let kept = 5
    /// Loads shorter than this were already warm and don't count.
    public static let minimum: Double = 20

    /// Adds one load time and keeps the newest `kept`.
    public static func adding(_ seconds: Double, to list: [Double]) -> [Double] {
        guard seconds >= minimum, seconds.isFinite else { return list }
        return Array((list + [seconds]).suffix(kept))
    }

    /// The middle of the recent loads; nil until there are two.
    public static func typical(_ list: [Double]) -> Double? {
        guard list.count >= 2 else { return nil }
        let sorted = list.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    /// "Usually about 6 min", "Taking longer than usual", or the plain line before there's a history.
    public static func line(typical: Double?, elapsed: Double) -> String {
        guard let typical else { return "This can take a few minutes" }
        if elapsed > typical * 1.25 + 30 { return "Taking longer than usual" }
        let minutes = max(1, Int((typical / 60).rounded()))
        return "Usually about \(minutes) min"
    }
}

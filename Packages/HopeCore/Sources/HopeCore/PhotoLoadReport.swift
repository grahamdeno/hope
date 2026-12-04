import Foundation

/// One line for the engine log (Settings > Models > Advanced) after each picture: how long the
/// photo model took to get ready, how long the whole picture took, and whether iOS had to prepare
/// the model for this phone again (the long warm-up) or reused its prepared copy.
/// Numbers and fixed words only, never a prompt.
public enum PhotoLoadReport {
    public enum Outcome: Sendable { case done, stopped, failed }

    public static func line(readySeconds: Double?, totalSeconds: Double, freshCopies: Int,
                            reusedLoaded: Bool, outcome: Outcome) -> String {
        var parts: [String] = []
        switch outcome {
        case .done: parts.append("picture done in \(duration(totalSeconds))")
        case .stopped: parts.append("picture stopped after \(duration(totalSeconds))")
        case .failed: parts.append("picture failed after \(duration(totalSeconds))")
        }
        if let readySeconds {
            parts.append("photo model ready in \(duration(readySeconds))")
        }
        if freshCopies > 0 {
            parts.append("prepared fresh for this phone (\(freshCopies) new \(freshCopies == 1 ? "copy" : "copies"))")
        } else if reusedLoaded {
            parts.append("model was already in memory")
        } else {
            parts.append("reused its prepared copy")
        }
        return parts.joined(separator: "; ")
    }

    /// "45 s", "6 min 10 s".
    public static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total) s" }
        let minutes = total / 60
        let rest = total % 60
        return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }
}

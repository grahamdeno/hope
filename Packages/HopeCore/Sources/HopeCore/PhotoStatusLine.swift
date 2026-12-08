import Foundation

/// The live status bubble under her text while a chat photo is made (Graham, 2026-12-08): one plain
/// line that updates as the photo goes from warming up to drawing to finishing to the check, with
/// the technical line (steps, clock) a tap away. No numbers but a percent and the time left.
public enum PhotoStatusLine {
    public enum Stage: Equatable, Sendable {
        case warming, cooling, drawing, finishing, checking, redrawing
    }

    public struct Line: Equatable, Sendable {
        public var stage: Stage
        public var title: String
        /// A second, quieter line (time left, or the first-load note). Nil when there's nothing to add.
        public var detail: String?
        /// 0...1 while drawing; nil when there's no real progress to show.
        public var fraction: Double?
    }

    /// What the bubble says. `retryNote` (a redraw after the check) wins until the new drawing starts.
    public static func line(phase: PictureProgress.Phase?, fraction: Double, secondsLeft: Double?,
                            firstLoad: Bool, retryNote: String? = nil) -> Line {
        let drawing: Bool
        switch phase {
        case .some(.drawing): drawing = true
        case .none: drawing = fraction > 0 && fraction < 1
        default: drawing = false
        }
        if let retryNote, !drawing {
            return Line(stage: .redrawing, title: retryNote, detail: nil, fraction: nil)
        }
        switch phase {
        case .some(.cooling):
            return Line(stage: .cooling, title: "Letting the phone cool down…", detail: nil, fraction: nil)
        case .some(.checking):
            return Line(stage: .checking, title: "Checking the photo…", detail: nil, fraction: nil)
        case .some(.finishing), .some(.decoding), .some(.detailing), .some(.sharpening):
            return Line(stage: .finishing, title: "Finishing touches…", detail: nil, fraction: nil)
        default:
            break
        }
        if drawing {
            let percent = Int((min(max(fraction, 0), 1) * 100).rounded())
            let title = (retryNote == nil ? "Drawing" : "Drawing a new one") + " · \(percent)%"
            return Line(stage: .drawing, title: title, detail: timeLeft(secondsLeft), fraction: fraction)
        }
        if fraction >= 1 {
            return Line(stage: .finishing, title: "Finishing touches…", detail: nil, fraction: nil)
        }
        return Line(stage: .warming, title: "Warming up her camera…",
                    detail: firstLoad ? "The first photo after an update takes a few minutes" : nil, fraction: nil)
    }

    /// "about 2 min left", "under a minute left", or nil until the pace is known.
    public static func timeLeft(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        if seconds < 60 { return "under a minute left" }
        return "about \(Int((seconds / 60).rounded(.up))) min left"
    }
}

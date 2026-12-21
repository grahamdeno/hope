import Foundation

/// Press-and-hold seek on a full-screen video: which third of the screen was pressed, how fast
/// to go forward, and how far to step back. The app applies this to `AVPlayer`; inline looping
/// videos in the chat are left alone.
public enum VideoSeek {
    public enum Zone: Equatable, Sendable {
        case rewind
        case middle
        case fastForward
    }

    public enum Direction: Equatable, Sendable {
        case backward
        case forward
    }

    /// How long a press must last before seek starts, so a short tap can still toggle controls.
    public static let holdDelay: TimeInterval = 0.2
    /// Finger travel, in points, that turns a press into a swipe instead of a seek.
    public static let moveSlop: Double = 16
    public static let startRate: Double = 2
    public static let maxRate: Double = 4
    /// Time on a hold at which the forward rate (and the rewind step) reach their maximum.
    public static let rampDuration: TimeInterval = 1.5
    public static let rewindInterval: TimeInterval = 0.1
    /// Playhead step back at the start of a rewind hold, applied once per `rewindInterval` (5×).
    public static let rewindStartStep: TimeInterval = 0.5
    /// Playhead step back after `rampDuration` (10×).
    public static let rewindMaxStep: TimeInterval = 1.0
    /// Double-tap on a side jumps by this many seconds.
    public static let jump: TimeInterval = 10
    /// Downward travel, in points, that turns a press-and-hold seek into swipe-down-to-close.
    public static let holdToDismissDistance: Double = 60

    /// During a hold, a clear downward drag (far enough, and mostly vertical) ends the seek and
    /// starts swipe-down-to-close. Small wobbles while holding keep seeking.
    public static func holdBecomesDismiss(dx: Double, dy: Double) -> Bool {
        guard dx.isFinite, dy.isFinite else { return false }
        return dy > holdToDismissDistance && dy > 2 * abs(dx)
    }

    /// Black behind a full-screen video while it's pulled down: solid at rest, fading out as it
    /// follows the finger (gone by about 300 points), so the page underneath shows through.
    public static func dismissBackdropOpacity(drag: Double) -> Double {
        guard drag.isFinite, drag > 0 else { return 1 }
        return max(0, 1 - drag / 300)
    }

    /// Before a hold or a tap is decided, a move past `moveSlop` that is mostly downward starts
    /// swipe-down-to-close.
    public static func startsDismiss(dx: Double, dy: Double) -> Bool {
        guard dx.isFinite, dy.isFinite else { return false }
        return hypot(dx, dy) > moveSlop && dy > 8 && dy > abs(dx)
    }

    /// Left third rewinds, right third fast-forwards, middle does neither. `x` and `width` are in
    /// the same space (points). A zero or invalid width is treated as the middle.
    public static func zone(x: Double, width: Double) -> Zone {
        guard width > 0, x.isFinite, width.isFinite else { return .middle }
        let t = x / width
        if t < 1.0 / 3.0 { return .rewind }
        if t > 2.0 / 3.0 { return .fastForward }
        return .middle
    }

    public static func direction(for zone: Zone) -> Direction? {
        switch zone {
        case .rewind: .backward
        case .fastForward: .forward
        case .middle: nil
        }
    }

    /// 2× at the start of the hold, about 4× after `rampDuration`, then held there.
    public static func forwardRate(held: TimeInterval) -> Double {
        ramp(from: startRate, to: maxRate, held: held)
    }

    /// Seconds to step the playhead back each `rewindInterval`.
    public static func rewindStep(held: TimeInterval) -> TimeInterval {
        ramp(from: rewindStartStep, to: rewindMaxStep, held: held)
    }

    /// Effective rewind speed (step ÷ interval), for the on-screen label.
    public static func rewindRate(held: TimeInterval) -> Double {
        guard rewindInterval > 0 else { return 0 }
        return rewindStep(held: held) / rewindInterval
    }

    public static func ramp(from start: Double, to end: Double, held: TimeInterval,
                            duration: TimeInterval = rampDuration) -> Double {
        guard start.isFinite, end.isFinite, held.isFinite, duration.isFinite, duration > 0 else {
            return start.isFinite ? start : 0
        }
        let t = min(1, max(0, held / duration))
        return start + (end - start) * t
    }

    public static func clamped(time: TimeInterval, duration: TimeInterval) -> TimeInterval {
        guard time.isFinite else { return 0 }
        guard duration.isFinite, duration > 0 else { return 0 }
        return min(duration, max(0, time))
    }

    public static func jumped(from time: TimeInterval, direction: Direction,
                              duration: TimeInterval, by amount: TimeInterval = jump) -> TimeInterval {
        let delta = direction == .forward ? amount : -amount
        return clamped(time: time + delta, duration: duration)
    }

    public static func rewound(from time: TimeInterval, held: TimeInterval,
                               duration: TimeInterval) -> TimeInterval {
        clamped(time: time - rewindStep(held: held), duration: duration)
    }

    /// On-screen label while seeking: "» 2x" or "« 5x".
    public static func indicator(_ direction: Direction, held: TimeInterval) -> String {
        switch direction {
        case .forward: "» \(formatRate(forwardRate(held: held)))"
        case .backward: "« \(formatRate(rewindRate(held: held)))"
        }
    }

    public static func formatRate(_ rate: Double) -> String {
        guard rate.isFinite else { return "0x" }
        if abs(rate - rate.rounded()) < 0.05 {
            return "\(Int(rate.rounded()))x"
        }
        return String(format: "%.1fx", rate)
    }

    /// The strip along the bottom of a full-screen video (points from the bottom edge) where a
    /// sideways drag scrubs the timeline instead of zooming (his request: the thumb zoom made
    /// scrubbing impossible). It covers the progress bar and the controls row.
    public static let scrubBandHeight: Double = 150
    /// The progress bar's side inset, so the finger lines up with the bar.
    public static let scrubInset: Double = 20

    /// True when a touch at `y` (from the top of a view `height` tall) starts in the scrub strip.
    public static func inScrubBand(y: Double, height: Double) -> Bool {
        guard height.isFinite, height > 0, y.isFinite else { return false }
        return y >= height - min(scrubBandHeight, height / 3)
    }

    /// A drag in the scrub strip scrubs when it starts more sideways than up or down.
    public static func scrubStarts(dx: Double, dy: Double) -> Bool {
        abs(dx) > abs(dy) && abs(dx) > 0
    }

    /// The time under the finger: the bar spans the width less `scrubInset` each side, so the
    /// finger on the bar's left end is 0 and on its right end is the whole length.
    public static func scrubTime(x: Double, width: Double, duration: TimeInterval) -> TimeInterval {
        guard duration.isFinite, duration > 0, width.isFinite, x.isFinite else { return 0 }
        let span = max(1, width - 2 * scrubInset)
        let fraction = min(1, max(0, (x - scrubInset) / span))
        return clamped(time: fraction * duration, duration: duration)
    }

    /// "1:05 / 4:30" while scrubbing.
    public static func clock(_ t: TimeInterval) -> String {
        let s = t.isFinite ? Int(max(0, t).rounded(.down)) : 0
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }

    /// 0...1 for the thin progress bar; 0 when the duration isn't known yet.
    public static func progress(time: TimeInterval, duration: TimeInterval) -> Double {
        guard duration.isFinite, duration > 0, time.isFinite else { return 0 }
        return min(1, max(0, time / duration))
    }
}

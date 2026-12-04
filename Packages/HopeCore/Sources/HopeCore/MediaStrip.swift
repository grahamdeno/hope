import Foundation

/// Which item a full-screen gallery is showing, which neighbors to keep loaded, and when a drag
/// turns the page instead of seeking or panning.
public enum MediaStrip {
    /// An index inside `count`, or 0 when there is nothing to show.
    public static func clamped(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(count - 1, max(0, index))
    }

    /// The current item and the ones beside it. Anything else stays unloaded.
    public static func resident(_ index: Int, count: Int) -> Set<Int> {
        guard count > 0 else { return [] }
        let current = clamped(index, count: count)
        return Set([current - 1, current, current + 1].filter { (0..<count).contains($0) })
    }

    /// "3 of 12". Empty when there is nothing to show.
    public static func label(index: Int, count: Int) -> String {
        guard count > 0 else { return "" }
        return "\(clamped(index, count: count) + 1) of \(count)"
    }

    /// Where the pager should land after the strip changes from `previous` to `next`.
    /// Nil when nothing is left, so the pager closes. Stays on the same photo when it is still
    /// there. When the photo on screen was removed, the next one takes its place, or the previous
    /// one if it was the last. `prefer` is a photo just deleted here: when Undo puts it back and
    /// it was not in `previous`, show that one.
    public static func indexAfterRemoval<ID: Equatable>(previous: [ID], showing index: Int, next: [ID], prefer: ID? = nil) -> Int? {
        guard !next.isEmpty else { return nil }
        if let prefer, !previous.contains(prefer), let at = next.firstIndex(of: prefer) {
            return at
        }
        if previous.indices.contains(index), let kept = next.firstIndex(of: previous[index]) {
            return kept
        }
        return min(max(0, index), next.count - 1)
    }

    /// A one-finger move turns the page only when the picture is fitted and the move is clearly
    /// sideways (farther across than down, and past `minimum`). A seek hold and a swipe down stay put.
    public static func turnsPage(dx: Double, dy: Double, zoomed: Bool, minimum: Double = VideoSeek.moveSlop) -> Bool {
        guard !zoomed, dx.isFinite, dy.isFinite, minimum.isFinite else { return false }
        return abs(dx) > minimum && abs(dx) > abs(dy)
    }

    /// -1 is the previous item (finger moves right), +1 the next, 0 stay. `width` is the page width.
    public static func step(dx: Double, width: Double) -> Int {
        guard width > 1, dx.isFinite else { return 0 }
        if dx <= -width * 0.18 { return 1 }
        if dx >= width * 0.18 { return -1 }
        return 0
    }
}

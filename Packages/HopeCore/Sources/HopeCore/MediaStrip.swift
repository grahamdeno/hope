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

    /// A one-finger move turns the page only when the picture is fitted and the move is clearly
    /// sideways (farther across than down, and past `minimum`). A seek hold and a swipe down stay put.
    public static func turnsPage(dx: Double, dy: Double, zoomed: Bool, minimum: Double = VideoSeek.moveSlop) -> Bool {
        guard !zoomed, dx.isFinite, dy.isFinite, minimum.isFinite else { return false }
        return abs(dx) > minimum && abs(dx) > abs(dy)
    }

    /// Where to land after removing the item at `index` from a strip of `count` items
    /// (`count` is the size before the removal). Nil means nothing is left. The same
    /// index then shows the following item. Removing the last item lands on the new last one.
    public static func indexAfterRemoval(of index: Int, count: Int) -> Int? {
        guard count > 1 else { return nil }
        let remaining = count - 1
        let landing = index < remaining ? index : remaining - 1
        return clamped(landing, count: remaining)
    }

    /// -1 is the previous item (finger moves right), +1 the next, 0 stay. `width` is the page width.
    public static func step(dx: Double, width: Double) -> Int {
        guard width > 1, dx.isFinite else { return 0 }
        if dx <= -width * 0.18 { return 1 }
        if dx >= width * 0.18 { return -1 }
        return 0
    }
}

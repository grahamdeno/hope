import Foundation

/// Where the chat shows a centered time line and where a bubble gets its tail, Messages-style.
public enum ChatTimeline {
    /// A time line goes above the first message and above any message that follows a quiet gap.
    public static let quietGap: TimeInterval = 60 * 60

    /// The positions that get a time line above them.
    public static func stamped(_ dates: [Date], gap: TimeInterval = quietGap) -> Set<Int> {
        var result = Set<Int>()
        for (index, date) in dates.enumerated() {
            if index == 0 || date.timeIntervalSince(dates[index - 1]) >= gap { result.insert(index) }
        }
        return result
    }

    /// One row of the chat for tail placement: who sent it, and whether it is a text bubble.
    public struct Row: Equatable {
        public let fromHim: Bool
        public let isText: Bool
        public init(fromHim: Bool, isText: Bool) {
            self.fromHim = fromHim
            self.isText = isText
        }
    }

    /// The text bubbles that get a tail: the last in a run from the same person. A run ends at a
    /// message from the other person, at a photo or other non-text row, or at a time line.
    public static func tailed(_ rows: [Row], stamped: Set<Int>) -> Set<Int> {
        var result = Set<Int>()
        for (index, row) in rows.enumerated() where row.isText {
            let next = index + 1
            if next >= rows.count || stamped.contains(next) || rows[next].fromHim != row.fromHim || !rows[next].isText {
                result.insert(index)
            }
        }
        return result
    }

    /// Rows where the sender changes from the row before (not the first row): a small gap goes
    /// above them, so each run of one sender's bubbles sits tight together, as in Messages.
    public static func turns(_ rows: [Row]) -> Set<Int> {
        var result = Set<Int>()
        for index in rows.indices.dropFirst() where rows[index].fromHim != rows[index - 1].fromHim {
            result.insert(index)
        }
        return result
    }
}

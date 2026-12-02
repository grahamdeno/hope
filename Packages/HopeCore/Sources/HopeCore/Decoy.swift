import Foundation

/// The secret pattern that opens the real app from the decoy chat. The screen is split into an
/// invisible 3 × 3 grid (cells 0...8, left to right, top to bottom). A stroke picks up a cell when
/// it passes close to that cell's centre; each cell counts once. The same rules run when he sets
/// the pattern in Settings and when he draws it on the decoy, so both see the same cells.
public enum DecoyPattern {
    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// Fewer cells than this is too easy to hit by accident (a plain scroll crosses three).
    public static let minimumCells = 4
    /// How close to a cell's centre the finger must pass, as a share of the screen (a cell is 1/3).
    public static let hitRadius = 0.12
    /// Long jumps between touch samples are filled in at this spacing so fast strokes still count.
    static let sampleStep = 0.02

    /// Centre of a cell in the same 0...1 space as the points.
    public static func center(of cell: Int) -> Point {
        let col = cell % 3
        let row = cell / 3
        return Point(x: (Double(col) + 0.5) / 3, y: (Double(row) + 0.5) / 3)
    }

    /// The cell under a point (0...1 in both directions), or nil when it isn't near any centre.
    public static func cell(at p: Point) -> Int? {
        guard p.x.isFinite, p.y.isFinite, p.x >= 0, p.x <= 1, p.y >= 0, p.y <= 1 else { return nil }
        let col = min(2, Int(p.x * 3))
        let row = min(2, Int(p.y * 3))
        let cell = row * 3 + col
        let c = center(of: cell)
        let dx = p.x - c.x, dy = p.y - c.y
        return dx * dx + dy * dy <= hitRadius * hitRadius ? cell : nil
    }

    /// Cells a stroke passes through, in order, each at most once.
    public static func cells(from points: [Point]) -> [Int] {
        var result: [Int] = []
        func visit(_ p: Point) {
            if let cell = cell(at: p), !result.contains(cell) { result.append(cell) }
        }
        var previous: Point?
        for p in points {
            if let prev = previous {
                let dist = hypot(p.x - prev.x, p.y - prev.y)
                if dist.isFinite, dist > sampleStep {
                    let steps = min(200, Int(dist / sampleStep))
                    for i in 1..<max(steps, 1) {
                        let t = Double(i) / Double(steps)
                        visit(Point(x: prev.x + (p.x - prev.x) * t, y: prev.y + (p.y - prev.y) * t))
                    }
                }
            }
            visit(p)
            previous = p
        }
        return result
    }

    /// Long enough to use as a pattern, with every cell on the grid and none repeated.
    public static func isUsable(_ cells: [Int]) -> Bool {
        cells.count >= minimumCells && Set(cells).count == cells.count && cells.allSatisfy { (0...8).contains($0) }
    }

    /// Text form that the app hashes before keeping it in the Keychain (never stored as-is).
    public static func encode(_ cells: [Int]) -> String {
        cells.map(String.init).joined(separator: "-")
    }
}

/// The decoy chat that shows instead of the real app when the decoy is on. Everything here is
/// ordinary small talk. Replies are canned and never depend on what was typed (beyond whether it
/// ends in a question mark), so nothing typed can steer them anywhere.
public enum DecoyChat {
    public struct Line: Equatable, Sendable {
        public let fromMe: Bool
        public let text: String
    }

    public static let contactName = "Sam"

    public static let opening: [Line] = [
        Line(fromMe: false, text: "Morning! Did you see it's supposed to rain all afternoon?"),
        Line(fromMe: true, text: "Ugh, yes. I was going to walk to the store."),
        Line(fromMe: false, text: "Take the umbrella by the door, it's the good one."),
        Line(fromMe: true, text: "Will do. Need anything while I'm out?"),
        Line(fromMe: false, text: "Coffee filters and maybe some bananas."),
        Line(fromMe: false, text: "Oh and the library books are due Friday."),
        Line(fromMe: true, text: "Got it, I'll drop them off on the way."),
        Line(fromMe: false, text: "Thanks! Dinner around 7?"),
        Line(fromMe: true, text: "Sounds good 👍"),
    ]

    static let general = [
        "Ha, fair enough.",
        "Sounds good to me.",
        "Ok, makes sense.",
        "Nice 🙂",
        "I'm just finishing a few errands, talk in a bit.",
        "Traffic was so slow today.",
        "Sure, whatever works for you.",
        "Haha ok.",
        "Good to know.",
        "I'm about to make some tea.",
        "Cool, let's figure it out later.",
        "Yep 👍",
        "The weather keeps changing its mind today.",
        "Sorry, was on a call. All good!",
    ]

    static let answers = [
        "Not sure, I'll check later.",
        "Hmm, good question. Let me think about it.",
        "No idea honestly 😅",
        "Maybe? I'll let you know.",
        "I'll have to look, can I get back to you?",
        "Probably! Remind me tonight.",
    ]

    /// Every reply the decoy can give.
    public static var allReplies: [String] { general + answers }

    /// The reply to the `turn`-th message he sends (0-based). Only whether the text ends with a
    /// question mark matters; the words themselves are never read.
    public static func reply(to text: String, turn: Int) -> String {
        let isQuestion = text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        let pool = isQuestion ? answers : general
        let index = ((turn % pool.count) + pool.count) % pool.count
        return pool[index]
    }

    /// A short, believable pause before the reply appears (seconds).
    public static func replyDelay(turn: Int) -> Double {
        1.2 + Double(((turn % 4) + 4) % 4) * 0.4
    }
}

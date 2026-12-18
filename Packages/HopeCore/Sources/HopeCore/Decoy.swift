import Foundation

/// The secret pattern that opens the real app from the decoy journal. The screen is split into an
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

/// The start-up gate's Z (his request, 2026-12-18). Until it has been drawn once, Hope opens to the
/// decoy journal and only a Z gets in. A Z of any size counts, anywhere on the screen: one stroke
/// that starts top left, runs along the top to the right, cuts down to the bottom left and runs
/// along the bottom to the right. Points are in the same 0...1 screen space as `DecoyPattern`.
public enum DecoyZ {
    /// Smallest Z, as a share of the screen's width and height, so a tap or a short swipe never counts.
    public static let minWidth = 0.3
    public static let minHeight = 0.15
    /// How far into its box (0...1) each corner of the Z may be.
    static let corner = 0.35

    public static func matches(_ points: [DecoyPattern.Point]) -> Bool {
        let pts = points.filter { $0.x.isFinite && $0.y.isFinite }
        guard pts.count >= 4,
              let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else { return false }
        let w = maxX - minX, h = maxY - minY
        guard w >= minWidth, h >= minHeight else { return false }
        // The stroke in its own box, so the size and place on screen don't matter.
        let n = pts.map { DecoyPattern.Point(x: ($0.x - minX) / w, y: ($0.y - minY) / h) }
        let lo = corner, hi = 1 - corner
        guard let first = n.first, let last = n.last,
              first.x <= lo, first.y <= lo, last.x >= hi, last.y >= hi else { return false }
        // Top right, then bottom left, in that order.
        guard let topRight = n.firstIndex(where: { $0.x >= hi && $0.y <= lo }),
              let bottomLeft = n[topRight...].firstIndex(where: { $0.x <= lo && $0.y >= hi }) else { return false }
        // The top line stays in the top half and the bottom line in the bottom half.
        guard n[...topRight].allSatisfy({ $0.y <= 0.5 }), n[bottomLeft...].allSatisfy({ $0.y >= 0.5 }) else { return false }
        // The diagonal crosses the middle.
        return n[topRight...bottomLeft].contains { abs($0.x - 0.5) <= 0.3 && abs($0.y - 0.5) <= 0.3 }
    }
}

/// One page in the decoy journal. Seeded pages are built in; anything he writes is `seeded == false`.
public struct DecoyEntry: Equatable, Sendable, Identifiable {
    public enum Mood: String, Codable, Sendable, CaseIterable {
        case calm, fine, good, tired
        public var label: String {
            switch self {
            case .calm: return "Calm"
            case .fine: return "Fine"
            case .good: return "Good"
            case .tired: return "Tired"
            }
        }
    }

    public var id: UUID
    public var date: Date
    public var title: String
    public var body: String
    public var mood: Mood
    /// A built-in page. Editing one copies the new words into the decoy store; the date stays.
    public var seeded: Bool
    /// True after the title or body has been saved again.
    public var edited: Bool

    public init(id: UUID, date: Date, title: String, body: String, mood: Mood, seeded: Bool, edited: Bool) {
        self.id = id
        self.date = date
        self.title = title
        self.body = body
        self.mood = mood
        self.seeded = seeded
        self.edited = edited
    }
}

/// The journal that shows instead of the real app. Seeds are ordinary notes from recent weeks.
/// What he writes or changes is kept in `Saved`, which the app stores apart from Hope's own data.
public enum DecoyJournal {
    /// His notes and any edits of the built-in pages. A seed edit keeps the seed's id and date.
    public struct Saved: Equatable, Sendable, Codable {
        public var written: [Written]
        public var edits: [Edit]

        public struct Written: Equatable, Sendable, Codable {
            public var id: UUID
            public var date: Date
            public var title: String
            public var body: String
            public var mood: DecoyEntry.Mood
            public var edited: Bool
        }

        public struct Edit: Equatable, Sendable, Codable {
            public var id: UUID
            public var title: String
            public var body: String
        }

        public init(written: [Written] = [], edits: [Edit] = []) {
            self.written = written
            self.edits = edits
        }

        public static let empty = Saved()
    }

    private struct Blueprint {
        let id: UUID
        let daysAgo: Int
        let title: String
        let body: String
        let mood: DecoyEntry.Mood
    }

    /// Stable ids so an edit saved today still matches the same page after a relaunch.
    private static let blueprints: [Blueprint] = [
        Blueprint(id: UUID(uuidString: "E1A00001-0000-4000-8000-000000000001")!, daysAgo: 1,
                  title: "A walk after work",
                  body: "The path by the river was quiet. I went out for about forty minutes. The air was cooler than I expected, and I was glad I took a jacket.",
                  mood: .calm),
        Blueprint(id: UUID(uuidString: "E1A00001-0000-4000-8000-000000000002")!, daysAgo: 3,
                  title: "Groceries",
                  body: "Stopped for milk, bread, and apples on the way home. The line was short for once. I also picked up coffee filters.",
                  mood: .fine),
        Blueprint(id: UUID(uuidString: "E1A00001-0000-4000-8000-000000000003")!, daysAgo: 6,
                  title: "The book on the train",
                  body: "Finished another chapter on the ride in. The story moves slowly, but I want to see what happens in the city. I'll read more tonight.",
                  mood: .good),
        Blueprint(id: UUID(uuidString: "E1A00001-0000-4000-8000-000000000004")!, daysAgo: 9,
                  title: "Gray morning",
                  body: "It stayed overcast until the middle of the afternoon. I kept the lamp on at the desk and got through the email I had been putting off.",
                  mood: .tired),
        Blueprint(id: UUID(uuidString: "E1A00001-0000-4000-8000-000000000005")!, daysAgo: 12,
                  title: "Errand at the office",
                  body: "Dropped the signed forms off before the first meeting. The rest of the day was calls and a long checklist. I left on time.",
                  mood: .fine),
        Blueprint(id: UUID(uuidString: "E1A00001-0000-4000-8000-000000000006")!, daysAgo: 15,
                  title: "Coffee on the corner",
                  body: "Tried the blend from the shop on the corner. A bit bitter on its own, fine with milk. I'll get the usual next time.",
                  mood: .fine),
        Blueprint(id: UUID(uuidString: "E1A00001-0000-4000-8000-000000000007")!, daysAgo: 18,
                  title: "Rain on the way home",
                  body: "It started raining a few blocks from the door. The coat was enough. I made soup and read for an hour.",
                  mood: .calm),
        Blueprint(id: UUID(uuidString: "E1A00001-0000-4000-8000-000000000008")!, daysAgo: 22,
                  title: "Sorting the desk",
                  body: "Spent the morning clearing papers and putting the old notebook on the shelf. The desk looks plain again, which is what I wanted.",
                  mood: .good),
    ]

    /// Built-in pages, newest first. Dates are counted back from the start of `day`.
    public static func seeds(on day: Date, calendar: Calendar = .current) -> [DecoyEntry] {
        let start = calendar.startOfDay(for: day)
        return blueprints.compactMap { item in
            guard let date = calendar.date(byAdding: .day, value: -item.daysAgo, to: start) else { return nil }
            return DecoyEntry(id: item.id, date: date, title: item.title, body: item.body, mood: item.mood, seeded: true, edited: false)
        }
        .sorted { $0.date > $1.date }
    }

    /// Seeds with his edits applied, plus the notes he added, newest first.
    public static func entries(saved: Saved, on day: Date, calendar: Calendar = .current) -> [DecoyEntry] {
        let edits = Dictionary(saved.edits.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let seeded = seeds(on: day, calendar: calendar).map { seed -> DecoyEntry in
            guard let edit = edits[seed.id] else { return seed }
            var copy = seed
            copy.title = edit.title
            copy.body = edit.body
            copy.edited = true
            return copy
        }
        let own = saved.written.map {
            DecoyEntry(id: $0.id, date: $0.date, title: $0.title, body: $0.body, mood: $0.mood, seeded: false, edited: $0.edited)
        }
        return (seeded + own).sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.title < rhs.title
        }
    }

    /// A short single-line preview for the list. The view shows it on two lines.
    public static func preview(_ body: String, limit: Int = 110) -> String {
        let flat = body
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard flat.count > limit else { return flat }
        let cut = flat.index(flat.startIndex, offsetBy: limit)
        let head = flat[..<cut]
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > 40 {
            return String(head[..<space]) + "…"
        }
        return String(head).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Title and body with surrounding space removed. Empty on both sides is not an entry.
    public static func cleaned(title: String, body: String) -> (title: String, body: String)? {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        var title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            let line = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            title = String(line.prefix(48)).trimmingCharacters(in: .whitespaces)
        }
        guard !title.isEmpty || !body.isEmpty else { return nil }
        if title.isEmpty { title = "Note" }
        return (title, body)
    }

    /// A new note dated `day`. Nil when there is nothing to save.
    public static func adding(title: String, body: String, on day: Date, to saved: Saved, id: UUID = UUID()) -> Saved? {
        guard let text = cleaned(title: title, body: body) else { return nil }
        var next = saved
        next.written.append(Saved.Written(id: id, date: day, title: text.title, body: text.body, mood: .fine, edited: false))
        return next
    }

    /// Saves a change. A built-in page is copied into `edits` and keeps its date. His own note keeps
    /// its date and is marked edited when the words changed.
    public static func updating(id: UUID, title: String, body: String, in saved: Saved, on day: Date, calendar: Calendar = .current) -> Saved? {
        guard let text = cleaned(title: title, body: body) else { return nil }
        if let index = saved.written.firstIndex(where: { $0.id == id }) {
            var next = saved
            let same = next.written[index].title == text.title && next.written[index].body == text.body
            next.written[index].title = text.title
            next.written[index].body = text.body
            if !same { next.written[index].edited = true }
            return next
        }
        guard let seed = seeds(on: day, calendar: calendar).first(where: { $0.id == id }) else { return nil }
        var next = saved
        next.edits.removeAll { $0.id == id }
        if seed.title != text.title || seed.body != text.body {
            next.edits.append(Saved.Edit(id: id, title: text.title, body: text.body))
        }
        return next
    }

    /// Removes a note he wrote. Built-in pages, edited or not, stay.
    public static func deleting(id: UUID, from saved: Saved) -> Saved? {
        guard saved.written.contains(where: { $0.id == id }) else { return nil }
        var next = saved
        next.written.removeAll { $0.id == id }
        return next
    }

    public static func canDelete(_ entry: DecoyEntry) -> Bool { !entry.seeded }

    public static func encode(_ saved: Saved) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(saved)) ?? Data()
    }

    public static func decode(_ data: Data) -> Saved {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Saved.self, from: data)) ?? .empty
    }
}

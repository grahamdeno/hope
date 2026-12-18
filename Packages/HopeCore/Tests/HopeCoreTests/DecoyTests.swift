import XCTest
@testable import HopeCore

/// The decoy journal's secret pattern and its pages.
final class DecoyPatternTests: XCTestCase {
    private func p(_ x: Double, _ y: Double) -> DecoyPattern.Point { .init(x: x, y: y) }

    func testCentresMapToTheirCells() {
        for cell in 0...8 {
            XCTAssertEqual(DecoyPattern.cell(at: DecoyPattern.center(of: cell)), cell)
        }
    }

    func testPointsBetweenCellsHitNothing() {
        XCTAssertNil(DecoyPattern.cell(at: p(1.0 / 3, 1.0 / 3)))
        XCTAssertNil(DecoyPattern.cell(at: p(0.0, 0.0)))
        XCTAssertNil(DecoyPattern.cell(at: p(-0.1, 0.5)))
        XCTAssertNil(DecoyPattern.cell(at: p(.nan, 0.5)))
    }

    func testStrokeCollectsCellsInOrderOnce() {
        // An L: down the left column, then along the bottom row, then back over the first cell.
        let stroke = [p(1.0 / 6, 1.0 / 6), p(1.0 / 6, 5.0 / 6), p(5.0 / 6, 5.0 / 6), p(1.0 / 6, 1.0 / 6)]
        let cells = DecoyPattern.cells(from: stroke)
        XCTAssertEqual(Array(cells.prefix(5)), [0, 3, 6, 7, 8])
        XCTAssertEqual(Set(cells).count, cells.count)
    }

    func testFastStrokeIsFilledIn() {
        // Only two samples, far apart: the middle cell is still picked up.
        XCTAssertEqual(DecoyPattern.cells(from: [p(1.0 / 6, 0.5), p(5.0 / 6, 0.5)]), [3, 4, 5])
    }

    func testSameStrokeOnDifferentScreenSizesGivesSameCells() {
        let a = [p(0.17, 0.16), p(0.5, 0.5), p(0.83, 0.84), p(0.83, 0.5)]
        let b = a.map { p($0.x * 0.98 + 0.01, $0.y * 1.01 - 0.005) }
        XCTAssertEqual(DecoyPattern.cells(from: a), DecoyPattern.cells(from: b))
    }

    func testScrollLikeStrokeIsTooShort() {
        let scroll = [p(0.5, 0.9), p(0.5, 0.1)]
        let cells = DecoyPattern.cells(from: scroll)
        XCTAssertEqual(cells, [7, 4, 1])
        XCTAssertFalse(DecoyPattern.isUsable(cells))
    }

    func testUsableAndEncode() {
        XCTAssertTrue(DecoyPattern.isUsable([0, 3, 6, 7]))
        XCTAssertFalse(DecoyPattern.isUsable([0, 3, 6]))
        XCTAssertFalse(DecoyPattern.isUsable([0, 3, 0, 7]))
        XCTAssertFalse(DecoyPattern.isUsable([0, 3, 6, 9]))
        XCTAssertEqual(DecoyPattern.encode([0, 3, 6, 7]), "0-3-6-7")
    }
}

final class DecoyJournalTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private var day: Date { Date(timeIntervalSince1970: 1_700_000_000) }

    func testSeedsAreRecentMundanePages() {
        let seeds = DecoyJournal.seeds(on: day, calendar: calendar)
        XCTAssertGreaterThanOrEqual(seeds.count, 6)
        XCTAssertLessThanOrEqual(seeds.count, 8)
        let start = calendar.startOfDay(for: day)
        XCTAssertEqual(seeds.map(\.date), seeds.map(\.date).sorted(by: >))
        for seed in seeds {
            XCTAssertTrue(seed.seeded)
            XCTAssertFalse(seed.edited)
            XCTAssertFalse(seed.title.isEmpty)
            XCTAssertFalse(seed.body.isEmpty)
            XCTAssertLessThan(seed.date, start)
            XCTAssertFalse(DecoyJournal.canDelete(seed))
        }
        XCTAssertEqual(Set(seeds.map(\.id)).count, seeds.count)
        XCTAssertEqual(DecoyJournal.seeds(on: day, calendar: calendar).map(\.id), seeds.map(\.id))
    }

    func testPreviewIsOneShortLine() {
        let text = "Line one is here.\n\nLine two continues the thought and goes on until the preview has to stop somewhere sensible."
        let preview = DecoyJournal.preview(text, limit: 60)
        XCTAssertFalse(preview.contains("\n"))
        XCTAssertTrue(preview.hasPrefix("Line one is here."))
        XCTAssertLessThan(preview.count, text.count)
        XCTAssertEqual(DecoyJournal.preview("  short   note  "), "short note")
    }

    func testBlankEntryIsRefused() {
        XCTAssertNil(DecoyJournal.cleaned(title: "  ", body: "\n"))
        XCTAssertNil(DecoyJournal.adding(title: " ", body: " ", on: day, to: .empty))
        let named = DecoyJournal.cleaned(title: "", body: "Bought milk.")
        XCTAssertEqual(named?.title, "Bought milk.")
    }

    func testWrittenNoteSavesAndDeletes() throws {
        let id = UUID(uuidString: "E1A00001-0000-4000-8000-000000000099")!
        let saved = DecoyJournal.adding(title: "  Library  ", body: " Returned a book. ", on: day, to: .empty, id: id)
        let pages = DecoyJournal.entries(saved: saved!, on: day, calendar: calendar)
        let note = try XCTUnwrap(pages.first { $0.id == id })
        XCTAssertEqual(note.title, "Library")
        XCTAssertEqual(note.body, "Returned a book.")
        XCTAssertEqual(note.date, day)
        XCTAssertEqual(note.seeded, false)
        XCTAssertEqual(note.edited, false)
        XCTAssertTrue(DecoyJournal.canDelete(note))
        XCTAssertEqual(pages.count, DecoyJournal.seeds(on: day, calendar: calendar).count + 1)
        let gone = DecoyJournal.deleting(id: id, from: saved!)
        XCTAssertFalse(DecoyJournal.entries(saved: gone!, on: day, calendar: calendar).contains { $0.id == id })
        XCTAssertNil(DecoyJournal.deleting(id: id, from: gone!))
    }

    func testSeedEditKeepsTheDateAndSurvivesRelaunch() throws {
        let seed = DecoyJournal.seeds(on: day, calendar: calendar)[0]
        let updated = DecoyJournal.updating(id: seed.id, title: " Desk ", body: " Cleared the papers. ", in: .empty, on: day, calendar: calendar)
        let data = DecoyJournal.encode(updated!)
        let loaded = DecoyJournal.decode(data)
        let page = try XCTUnwrap(DecoyJournal.entries(saved: loaded, on: day, calendar: calendar).first { $0.id == seed.id })
        XCTAssertEqual(page.title, "Desk")
        XCTAssertEqual(page.body, "Cleared the papers.")
        XCTAssertEqual(page.date, seed.date)
        XCTAssertEqual(page.seeded, true)
        XCTAssertEqual(page.edited, true)
        XCTAssertFalse(DecoyJournal.canDelete(page))
        XCTAssertNil(DecoyJournal.deleting(id: seed.id, from: loaded))
        XCTAssertEqual(loaded.edits.count, 1)
        XCTAssertTrue(loaded.written.isEmpty)
    }

    func testOwnNoteKeepsItsDateWhenEdited() {
        let id = UUID()
        let saved = DecoyJournal.adding(title: "Errand", body: "Forms.", on: day, to: .empty, id: id)!
        let later = day.addingTimeInterval(86_400)
        let edited = DecoyJournal.updating(id: id, title: "Errand", body: "Forms dropped off.", in: saved, on: later, calendar: calendar)
        let page = DecoyJournal.entries(saved: edited!, on: later, calendar: calendar).first { $0.id == id }
        XCTAssertEqual(page?.date, day)
        XCTAssertEqual(page?.body, "Forms dropped off.")
        XCTAssertEqual(page?.edited, true)
        let same = DecoyJournal.updating(id: id, title: "Errand", body: "Forms dropped off.", in: edited!, on: later, calendar: calendar)
        XCTAssertEqual(DecoyJournal.entries(saved: same!, on: later, calendar: calendar).first { $0.id == id }?.edited, true)
    }

    func testRestoringASeedClearsTheEdit() {
        let seed = DecoyJournal.seeds(on: day, calendar: calendar)[0]
        let edited = DecoyJournal.updating(id: seed.id, title: "Changed", body: "Different.", in: .empty, on: day, calendar: calendar)!
        let restored = DecoyJournal.updating(id: seed.id, title: seed.title, body: seed.body, in: edited, on: day, calendar: calendar)
        let page = DecoyJournal.entries(saved: restored!, on: day, calendar: calendar).first { $0.id == seed.id }
        XCTAssertEqual(page?.edited, false)
        XCTAssertEqual(page?.title, seed.title)
        XCTAssertTrue(restored!.edits.isEmpty)
    }

    func testUnknownEditIsRefusedAndCorruptDataIsEmpty() {
        XCTAssertNil(DecoyJournal.updating(id: UUID(), title: "No", body: "Page.", in: .empty, on: day, calendar: calendar))
        XCTAssertEqual(DecoyJournal.decode(Data("nope".utf8)), .empty)
    }
}

/// The start-up gate's Z.
final class DecoyZTests: XCTestCase {
    private func p(_ x: Double, _ y: Double) -> DecoyPattern.Point { .init(x: x, y: y) }

    /// A Z through the given corners, sampled densely like real touches.
    private func z(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [DecoyPattern.Point] {
        let corners = [p(x0, y0), p(x1, y0), p(x0, y1), p(x1, y1)]
        var out: [DecoyPattern.Point] = []
        for (a, b) in zip(corners, corners.dropFirst()) {
            for i in 0..<20 {
                let t = Double(i) / 20
                out.append(p(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t))
            }
        }
        out.append(corners[3])
        return out
    }

    func testFullScreenZ() {
        XCTAssertTrue(DecoyZ.matches(z(0.1, 0.15, 0.9, 0.85)))
    }

    func testSmallZAnywhere() {
        XCTAssertTrue(DecoyZ.matches(z(0.5, 0.6, 0.85, 0.8)))
    }

    func testWobblyZ() {
        let wobbly = z(0.2, 0.2, 0.8, 0.7).enumerated().map { i, q in p(q.x + (i % 2 == 0 ? 0.01 : -0.01), q.y + (i % 3 == 0 ? 0.01 : 0)) }
        XCTAssertTrue(DecoyZ.matches(wobbly))
    }

    func testBackwardsZDoesNotCount() {
        XCTAssertFalse(DecoyZ.matches(Array(z(0.1, 0.15, 0.9, 0.85).reversed())))
    }

    func testMirroredZDoesNotCount() {
        // An S-like stroke: along the top to the left, then down to the bottom right, then left.
        XCTAssertFalse(DecoyZ.matches(z(0.9, 0.15, 0.1, 0.85)))
    }

    func testTinyZAndTapsDoNotCount() {
        XCTAssertFalse(DecoyZ.matches(z(0.4, 0.4, 0.5, 0.45)))
        XCTAssertFalse(DecoyZ.matches([p(0.5, 0.5), p(0.5, 0.5), p(0.5, 0.5), p(0.5, 0.5)]))
    }

    func testStraightSwipesDoNotCount() {
        let down = (0...40).map { p(0.5, 0.1 + Double($0) * 0.02) }
        let diagonal = (0...40).map { p(0.1 + Double($0) * 0.02, 0.1 + Double($0) * 0.02) }
        XCTAssertFalse(DecoyZ.matches(down))
        XCTAssertFalse(DecoyZ.matches(diagonal))
    }

    func testSevenShapeDoesNotCount() {
        // Top line and diagonal, no bottom line: ends bottom left.
        var seven = z(0.1, 0.15, 0.9, 0.85)
        seven.removeLast(21)
        XCTAssertFalse(DecoyZ.matches(seven))
    }

    func testBadPointsAreIgnored() {
        XCTAssertFalse(DecoyZ.matches([p(.nan, 0.1), p(.infinity, 0.2)]))
        XCTAssertFalse(DecoyZ.matches([]))
    }
}

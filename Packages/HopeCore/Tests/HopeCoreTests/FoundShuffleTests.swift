import XCTest
@testable import HopeCore

/// The shuffle-cycle picker and the pacing for what he sends to Hope. Placeholder data only.
final class FoundShuffleTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func records(_ count: Int) -> [FoundRecord] {
        (0..<count).map { FoundRecord(id: UUID(), savedAt: t0.addingTimeInterval(Double($0) * 60)) }
    }

    /// Plays `shows` showings and returns the ids in order.
    private func play(_ records: inout [FoundRecord], shows: Int, seed: Int) -> [UUID] {
        var order: [UUID] = []
        var generator = SplitMix(seed: UInt64(seed))
        for step in 0..<shows {
            guard let pick = FoundShuffle.pick(from: records, random: Int(truncatingIfNeeded: generator.next() >> 2)) else { break }
            let index = records.firstIndex { $0.id == pick.id }!
            records[index].markShown(pick, at: t0.addingTimeInterval(Double(step) * 3 * 3600))
            order.append(pick.id)
        }
        return order
    }

    func testNothingToPick() {
        XCTAssertNil(FoundShuffle.pick(from: [], random: 3))
    }

    func testEveryItemOnceBeforeAnyRepeat() {
        for seed in 1...40 {
            var items = records(7)
            let order = play(&items, shows: 7, seed: seed)
            XCTAssertEqual(Set(order).count, 7, "seed \(seed)")
        }
    }

    func testCyclesStayWholeAcrossManyRounds() {
        for seed in 1...30 {
            var items = records(5)
            let order = play(&items, shows: 5 * 8, seed: seed)
            for round in 0..<8 {
                let slice = order[(round * 5)..<(round * 5 + 5)]
                XCTAssertEqual(Set(slice).count, 5, "seed \(seed) round \(round)")
            }
            XCTAssertTrue(items.allSatisfy { $0.shownCount == 8 })
            XCTAssertTrue(items.allSatisfy { $0.shownInCycle == 8 })
        }
    }

    func testNewCycleNeverOpensWithTheLastShown() {
        for seed in 1...200 {
            var items = records(4)
            let order = play(&items, shows: 4 * 6, seed: seed)
            for round in 1..<6 {
                XCTAssertNotEqual(order[round * 4], order[round * 4 - 1], "seed \(seed) round \(round)")
            }
        }
        // Two items alternate.
        var two = records(2)
        let order = play(&two, shows: 8, seed: 9)
        for index in 1..<order.count { XCTAssertNotEqual(order[index], order[index - 1]) }
    }

    func testOneItemIsStillPickedWhenAsked() {
        var one = records(1)
        let order = play(&one, shows: 3, seed: 5)
        XCTAssertEqual(order.count, 3)
        XCTAssertEqual(one[0].shownCount, 3)
        XCTAssertEqual(one[0].shownInCycle, 3)
    }

    func testItemSavedMidCycleIsShownBeforeAnyRepeat() {
        var items = records(4)
        _ = play(&items, shows: 2, seed: 3)            // two of four shown in cycle 1
        let late = FoundRecord(id: UUID(), savedAt: t0.addingTimeInterval(9999))
        items.append(late)                              // waits in cycle 1 like the two unshown ones
        var seen: Set<UUID> = []
        for step in 0..<3 {
            let pick = FoundShuffle.pick(from: items, random: step * 7 + 1)!
            XCTAssertEqual(pick.cycle, 1)
            XCTAssertFalse(items.first { $0.id == pick.id }!.shownInCycle >= 1, "repeat inside the cycle")
            seen.insert(pick.id)
            let index = items.firstIndex { $0.id == pick.id }!
            items[index].markShown(pick, at: t0.addingTimeInterval(Double(100 + step)))
        }
        XCTAssertEqual(seen.count, 3)
        XCTAssertTrue(seen.contains(late.id))
        XCTAssertEqual(FoundShuffle.pick(from: items, random: 0)?.cycle, 2)
    }

    func testDeletingItemsKeepsTheCycleGoing() {
        var items = records(4)
        _ = play(&items, shows: 3, seed: 11)
        let waitingID = FoundShuffle.waiting(items).first!.id
        items.removeAll { $0.id == waitingID }          // the one still waiting is deleted
        // Everything left was shown, so the next pick opens cycle 2 with one of them.
        let pick = FoundShuffle.pick(from: items, random: 4)!
        XCTAssertEqual(pick.cycle, 2)
        XCTAssertTrue(items.contains { $0.id == pick.id })
    }

    func testLegacyPostedCountAsShownOnce() {
        let old = FoundRecord.alreadyPosted(at: t0)
        XCTAssertEqual(old.shownCount, 1)
        XCTAssertEqual(old.shownInCycle, 1)
        XCTAssertEqual(old.lastShownAt, t0)
        // Two old posts and a new one: the new one comes first, then a new cycle starts.
        var items = [FoundRecord.alreadyPosted(at: t0), FoundRecord.alreadyPosted(at: t0.addingTimeInterval(60)),
                     FoundRecord(savedAt: t0.addingTimeInterval(120))]
        let first = FoundShuffle.pick(from: items, random: 123)!
        XCTAssertEqual(first.id, items[2].id)
        XCTAssertEqual(first.cycle, 1)
        items[2].markShown(first, at: t0.addingTimeInterval(200))
        let next = FoundShuffle.pick(from: items, random: 0)!
        XCTAssertEqual(next.cycle, 2)
        XCTAssertNotEqual(next.id, items[2].id)         // not the one just shown
    }

    func testSamePickForSameRandomNumberAndNegativeIsFine() {
        let items = records(6)
        XCTAssertEqual(FoundShuffle.pick(from: items, random: 17), FoundShuffle.pick(from: items, random: 17))
        XCTAssertNotNil(FoundShuffle.pick(from: items, random: -5))
        XCTAssertNotNil(FoundShuffle.pick(from: items, random: Int.min))
    }

    func testRoughlyEvenAcrossCycles() {
        var items = records(6)
        _ = play(&items, shows: 6 * 50, seed: 77)
        XCTAssertTrue(items.allSatisfy { $0.shownCount == 50 })
    }

    // MARK: Lines for his own pictures

    func testLinesForHisOwnPictures() {
        XCTAssertFalse(FoundMediaLines.fromHimLines.isEmpty)
        for line in FoundMediaLines.fromHimLines {
            XCTAssertLessThanOrEqual(line.count, 40, line)
            XCTAssertFalse(FoundMediaLines.lines.contains(line))
        }
        XCTAssertTrue(FoundMediaLines.fromHimLines.contains(FoundMediaLines.pick(avoiding: [], random: 5, fromHim: true)))
        XCTAssertTrue(FoundMediaLines.lines.contains(FoundMediaLines.pick(avoiding: [], random: 5)))
        let recent = Array(FoundMediaLines.fromHimLines.dropLast())
        XCTAssertEqual(FoundMediaLines.pick(avoiding: recent, random: 3, fromHim: true), FoundMediaLines.fromHimLines.last)
        let text = FoundMediaLines.instruction(kind: .image, fromHim: true)
        XCTAssertTrue(text.contains("he sent you"))
        XCTAssertTrue(text.contains("do not describe it"))
        XCTAssertTrue(FoundMediaLines.instruction(kind: .gif).contains("a GIF"))
    }

    // MARK: Pacing

    func testFrequencyGaps() {
        XCTAssertNil(FoundFrequency.off.minimumGap)
        XCTAssertEqual(FoundFrequency.sometimes.minimumGap, 3 * 3600)
        XCTAssertLessThan(FoundFrequency.often.minimumGap!, FoundFrequency.sometimes.minimumGap!)
        XCTAssertLessThan(FoundFrequency.sometimes.minimumGap!, FoundFrequency.rarely.minimumGap!)
        XCTAssertEqual(FoundFrequency(stored: nil), .sometimes)
        XCTAssertEqual(FoundFrequency(stored: "nonsense"), .sometimes)
        XCTAssertEqual(FoundFrequency(stored: "off"), .off)
        XCTAssertEqual(FoundFrequency.allCases.map(\.title), ["Off", "Rarely", "Sometimes", "Often"])
    }

    func testDueOnlyAfterTheGapAndTheQuietTime() {
        let now = t0.addingTimeInterval(10 * 3600)
        var items = records(3)                          // saved long ago, never shown
        XCTAssertTrue(FoundPacing.isDue(frequency: .sometimes, records: items, now: now))
        XCTAssertFalse(FoundPacing.isDue(frequency: .off, records: items, now: now))
        XCTAssertFalse(FoundPacing.isDue(frequency: .sometimes, records: [], now: now))
        // Shown two hours ago: not yet for Sometimes (3 h), yes for Often (1 h), not for Rarely (12 h).
        items[0].markShown(FoundShuffle.Pick(id: items[0].id, cycle: 1), at: now.addingTimeInterval(-2 * 3600))
        XCTAssertFalse(FoundPacing.isDue(frequency: .sometimes, records: items, now: now))
        XCTAssertTrue(FoundPacing.isDue(frequency: .often, records: items, now: now))
        XCTAssertFalse(FoundPacing.isDue(frequency: .rarely, records: items, now: now))
        XCTAssertTrue(FoundPacing.isDue(frequency: .sometimes, records: items, now: now.addingTimeInterval(3600 + 1)))
    }

    func testNothingComesRightAfterASave() {
        let now = t0.addingTimeInterval(20 * 3600)
        let items = records(3) + [FoundRecord(savedAt: now.addingTimeInterval(-5 * 60))]
        XCTAssertFalse(FoundPacing.isDue(frequency: .often, records: items, now: now))
        XCTAssertTrue(FoundPacing.isDue(frequency: .often, records: items, now: now.addingTimeInterval(FoundPacing.quietAfterSave)))
    }

    func testASingleShownItemIsNotRepeatedOnItsOwn() {
        let now = t0.addingTimeInterval(50 * 3600)
        var one = records(1)
        XCTAssertTrue(FoundPacing.isDue(frequency: .sometimes, records: one, now: now))
        one[0].markShown(FoundShuffle.Pick(id: one[0].id, cycle: 1), at: t0.addingTimeInterval(3600))
        XCTAssertFalse(FoundPacing.isDue(frequency: .often, records: one, now: now))
    }
}

/// A small seeded generator so the shuffles in these tests are repeatable.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

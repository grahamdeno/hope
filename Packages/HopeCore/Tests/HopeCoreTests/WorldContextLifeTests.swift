import XCTest
@testable import HopeCore

final class WorldContextLifeTests: XCTestCase {
    func testFocusLinesAndHold() {
        XCTAssertNil(WorldContext.focusLine(nil))
        XCTAssertTrue(WorldContext.focusLine(.driving)!.contains("driving"))
        XCTAssertTrue(WorldContext.holdsInitiative(.work))
        XCTAssertTrue(WorldContext.holdsInitiative(.sleep))
        XCTAssertTrue(WorldContext.holdsInitiative(.driving))
        XCTAssertFalse(WorldContext.holdsInitiative(.personal))
        XCTAssertFalse(WorldContext.holdsInitiative(nil))
    }

    func testPlaceFromDistances() {
        XCTAssertEqual(WorldContext.place(distanceToHome: 100, distanceToWork: 9000), .home)
        XCTAssertEqual(WorldContext.place(distanceToHome: 9000, distanceToWork: 50), .work)
        XCTAssertEqual(WorldContext.place(distanceToHome: 9000, distanceToWork: 8000), .out)
        XCTAssertEqual(WorldContext.place(distanceToHome: 400_000, distanceToWork: nil), .traveling)
        XCTAssertEqual(WorldContext.place(distanceToHome: nil, distanceToWork: 3000), .out)
        XCTAssertNil(WorldContext.place(distanceToHome: nil, distanceToWork: nil))
        XCTAssertEqual(WorldContext.placeLine(.home), "He's at home.")
    }

    func testMergedSleepCountsOverlapOnce() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        let intervals = [
            DateInterval(start: t, duration: 3600),
            DateInterval(start: t.addingTimeInterval(1800), duration: 3600),
            DateInterval(start: t.addingTimeInterval(4 * 3600), duration: 1800),
        ]
        XCTAssertEqual(WorldContext.mergedDuration(intervals), 1.5 * 3600 + 1800, accuracy: 0.001)
        XCTAssertEqual(WorldContext.mergedDuration([]), 0)
    }

    func testHealthLine() {
        let line = WorldContext.healthLine(sleep: 6 * 3600 + 40 * 60, steps: 4210, workouts: [.init(name: "run", minutes: 35)])
        XCTAssertEqual(line, "His health: slept 6 h 40 m last night; 4,210 steps today; a 35-minute run.")
        XCTAssertNil(WorldContext.healthLine(sleep: 600, steps: 0, workouts: []))
        XCTAssertEqual(WorldContext.healthLine(sleep: nil, steps: 1_234_567, workouts: []), "His health: 1,234,567 steps today.")
    }

    func testNowPlayingAndReminders() {
        XCTAssertEqual(WorldContext.nowPlayingLine(title: "SONG_A", artist: "ARTIST_A"), "He's listening to SONG_A by ARTIST_A.")
        XCTAssertEqual(WorldContext.nowPlayingLine(title: "SONG_A", artist: nil), "He's listening to SONG_A.")
        XCTAssertNil(WorldContext.nowPlayingLine(title: " ", artist: "ARTIST_A"))
        XCTAssertEqual(WorldContext.remindersLine(["TASK_A", "TASK_B", "TASK_C", "TASK_D"], intimate: false),
                       "His reminders due today: TASK_A; TASK_B; TASK_C.")
        XCTAssertNil(WorldContext.remindersLine([], intimate: false))
        XCTAssertNil(WorldContext.remindersLine(["call his son"], intimate: true))
    }

    func testPriorityOrderKeepsFocusFirst() {
        let lines = WorldContext.noteLines([WorldContext.focusLine(.work), nil, "WX"])
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0], WorldContext.hint)
        XCTAssertTrue(lines[1].contains("Work"))
    }
}

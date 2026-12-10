import XCTest
@testable import HopeCore

final class MorningMessageTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private let settings = MorningMessage.Settings()

    private func decide(_ now: Date, settings s: MorningMessage.Settings? = nil, charging: Bool = true, hot: Bool = false,
                        ready: MorningMessage.Ready? = nil, last: Date? = nil) -> MorningMessage.Decision {
        MorningMessage.decide(now: now, settings: s ?? settings, ready: ready, delivered: nil, lastFromHim: last,
                              charging: charging, hot: hot, chatReady: true, photoReady: true, calendar: cal)
    }

    func testNextWakeIsTodayUntilNoonThenTomorrow() {
        XCTAssertEqual(MorningMessage.nextWake(now: at(10, 2), settings: settings, calendar: cal), at(10, 7))
        XCTAssertEqual(MorningMessage.nextWake(now: at(10, 11), settings: settings, calendar: cal), at(10, 7))
        XCTAssertEqual(MorningMessage.nextWake(now: at(10, 13), settings: settings, calendar: cal), at(11, 7))
        XCTAssertEqual(MorningMessage.nextWake(now: at(10, 23), settings: settings, calendar: cal), at(11, 7))
    }

    func testBeginsThreeHoursBeforeWake() {
        XCTAssertEqual(MorningMessage.nextBeginDate(now: at(10, 22), settings: settings, ready: nil, delivered: nil, calendar: cal), at(11, 4))
        XCTAssertEqual(MorningMessage.nextBeginDate(now: at(11, 5), settings: settings, ready: nil, delivered: nil, calendar: cal),
                       at(11, 5).addingTimeInterval(60))
        XCTAssertEqual(MorningMessage.nextBeginDate(now: at(11, 5), settings: settings, ready: nil, delivered: "2026-12-11", calendar: cal),
                       at(12, 4))
    }

    func testWaitsUntilWindowAndCharger() {
        XCTAssertEqual(decide(at(11, 1)), .wait(.tooEarly))
        XCTAssertEqual(decide(at(11, 4, 30), charging: false), .wait(.notCharging))
        XCTAssertEqual(decide(at(11, 4, 30), hot: true), .wait(.hot))
        XCTAssertEqual(decide(at(11, 4, 30)), .run(.writeText))
        // Past his wake time nothing new starts.
        XCTAssertEqual(decide(at(11, 7, 30)), .skip)
        var ready = MorningMessage.Ready(day: "2026-12-11", text: "T", photoDone: false, lastFromHim: at(10, 23), writtenAt: at(11, 4))
        XCTAssertEqual(decide(at(11, 5), ready: ready, last: at(10, 23)), .run(.drawPhoto))
        // He wrote after it was written: rewritten while there's time.
        XCTAssertEqual(decide(at(11, 5), ready: ready, last: at(11, 4, 30)), .run(.writeText))
        XCTAssertEqual(decide(at(11, 6, 45), ready: ready, last: at(11, 4, 30)), .run(.drawPhoto))
        ready.photoDone = true
        XCTAssertEqual(decide(at(11, 5), ready: ready, last: at(10, 23)), .skip)
    }

    func testDeliveredOrOffSkips() {
        XCTAssertEqual(MorningMessage.decide(now: at(11, 5), settings: settings, ready: nil, delivered: "2026-12-11", lastFromHim: nil,
                                             charging: true, hot: false, chatReady: true, photoReady: true, calendar: cal), .skip)
        XCTAssertEqual(decide(at(11, 5), settings: MorningMessage.Settings(enabled: false)), .skip)
    }

    func testNoPhotoWhenSwitchedOff() {
        let ready = MorningMessage.Ready(day: "2026-12-11", text: "T", photoDone: false, lastFromHim: nil, writtenAt: at(11, 4))
        XCTAssertEqual(decide(at(11, 5), settings: MorningMessage.Settings(withPhoto: false), ready: ready), .skip)
    }

    func testShowsInTheMorningOnly() {
        let ready = MorningMessage.Ready(day: "2026-12-11", text: "T", photoDone: true, lastFromHim: nil, writtenAt: at(11, 4))
        XCTAssertFalse(MorningMessage.shouldShow(now: at(11, 5), settings: settings, ready: ready, calendar: cal))
        XCTAssertTrue(MorningMessage.shouldShow(now: at(11, 5, 45), settings: settings, ready: ready, calendar: cal))
        XCTAssertTrue(MorningMessage.shouldShow(now: at(11, 11), settings: settings, ready: ready, calendar: cal))
        XCTAssertFalse(MorningMessage.shouldShow(now: at(11, 12, 30), settings: settings, ready: ready, calendar: cal))
        XCTAssertTrue(MorningMessage.isExpired(ready, now: at(11, 12, 30), settings: settings, calendar: cal))
        XCTAssertFalse(MorningMessage.isExpired(ready, now: at(11, 6), settings: settings, calendar: cal))
    }

    func testInstructionAndScenesStayNeutral() {
        XCTAssertTrue(MorningMessage.instruction(wakeAt: "7:00 AM", userName: "NAME_A").contains("NAME_A"))
        XCTAssertFalse(MorningMessage.scenes.isEmpty)
        for scene in MorningMessage.scenes { XCTAssertFalse(ImagePrompt.mentionsMinor(scene)) }
    }
}

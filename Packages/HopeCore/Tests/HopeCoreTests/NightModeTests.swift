import XCTest
@testable import HopeCore

final class NightModeTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func phone(_ charging: Bool, _ level: Double?, _ thermal: NightlyComic.ThermalBand = .nominal) -> NightMode.Phone {
        NightMode.Phone(charging: charging, batteryLevel: level, thermal: thermal)
    }

    // MARK: Pause rules

    func testHeatPausesWhetherChargingOrNot() {
        XCTAssertEqual(NightMode.pauseReason(phone(true, 0.9, .serious)), .tooHot)
        XCTAssertEqual(NightMode.pauseReason(phone(true, 0.9, .critical)), .tooHot)
        XCTAssertEqual(NightMode.pauseReason(phone(false, 0.1, .serious)), .tooHot)
        XCTAssertNil(NightMode.pauseReason(phone(true, 0.9, .fair)))
        XCTAssertNil(NightMode.pauseReason(phone(true, 0.9, .nominal)))
        // Cooling back to fair resumes.
        XCTAssertNil(NightMode.pauseReason(phone(true, 0.9, .fair), current: .tooHot))
    }

    func testLowBatteryPausesOnlyOffTheCharger() {
        XCTAssertEqual(NightMode.pauseReason(phone(false, 0.19)), .lowBattery)
        XCTAssertNil(NightMode.pauseReason(phone(false, 0.20)))
        XCTAssertNil(NightMode.pauseReason(phone(false, 0.80)))
        XCTAssertNil(NightMode.pauseReason(phone(true, 0.05)), "charging never pauses for the battery")
    }

    func testLowBatteryWaitsFor25PercentOrTheCharger() {
        XCTAssertEqual(NightMode.pauseReason(phone(false, 0.22), current: .lowBattery), .lowBattery)
        XCTAssertNil(NightMode.pauseReason(phone(false, 0.25), current: .lowBattery))
        XCTAssertNil(NightMode.pauseReason(phone(true, 0.10), current: .lowBattery))
    }

    func testUnknownBatteryNeverPausesForBattery() {
        XCTAssertNil(NightMode.pauseReason(phone(false, nil)))
        XCTAssertNil(NightMode.pauseReason(phone(false, -1)))
        XCTAssertNil(NightMode.pauseReason(phone(false, .nan)))
    }

    func testChargingWarningAndComicReason() {
        XCTAssertTrue(NightMode.warnNotCharging(phone(false, 0.9)))
        XCTAssertFalse(NightMode.warnNotCharging(phone(true, 0.9)))
        XCTAssertEqual(NightMode.comicReason(.tooHot), .tooHot)
        XCTAssertEqual(NightMode.comicReason(.lowBattery), .noCharger)
    }

    // MARK: End time

    func testEndDateIsTheNextMorningHour() {
        // Evening start: next morning at 7.
        XCTAssertEqual(NightMode.endDate(startedAt: date(1, 2, 22, 30), endHour: 7, calendar: calendar), date(1, 3, 7))
        // After midnight, before 7: this morning.
        XCTAssertEqual(NightMode.endDate(startedAt: date(1, 3, 1), endHour: 7, calendar: calendar), date(1, 3, 7))
        // Exactly 7 or later: tomorrow.
        XCTAssertEqual(NightMode.endDate(startedAt: date(1, 3, 7), endHour: 7, calendar: calendar), date(1, 4, 7))
        XCTAssertEqual(NightMode.endDate(startedAt: date(1, 3, 14), endHour: 7, calendar: calendar), date(1, 4, 7))
        // Other hours, clamped.
        XCTAssertEqual(NightMode.endDate(startedAt: date(1, 2, 22), endHour: 9, calendar: calendar), date(1, 3, 9))
        XCTAssertEqual(NightMode.endDate(startedAt: date(1, 2, 22), endHour: 30, calendar: calendar), date(1, 2, 23))
        XCTAssertEqual(NightMode.endDate(startedAt: date(1, 2, 22), endHour: -4, calendar: calendar), date(1, 3, 0))
        // Year end.
        XCTAssertEqual(NightMode.endDate(startedAt: date(12, 31, 23), endHour: 7, calendar: calendar),
                       calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 7))!)
    }

    func testShouldEnd() {
        let start = date(1, 2, 23)
        let ends = date(1, 3, 7)
        let busy = NightMode.Work(runnableJobs: 2, nightlyPending: true)
        let empty = NightMode.Work(runnableJobs: 0, nightlyPending: false)
        XCTAssertNil(NightMode.shouldEnd(now: date(1, 3, 3), startedAt: start, endsAt: ends, work: busy))
        XCTAssertEqual(NightMode.shouldEnd(now: ends, startedAt: start, endsAt: ends, work: busy), .morning)
        XCTAssertEqual(NightMode.shouldEnd(now: date(1, 3, 8), startedAt: start, endsAt: ends, work: busy), .morning)
        XCTAssertEqual(NightMode.shouldEnd(now: date(1, 3, 3), startedAt: start, endsAt: ends, work: empty), .allDone)
        // Not in the first minute (jobs from before are still coming back).
        XCTAssertNil(NightMode.shouldEnd(now: start.addingTimeInterval(30), startedAt: start, endsAt: ends, work: empty))
        XCTAssertEqual(NightMode.shouldEnd(now: start.addingTimeInterval(60), startedAt: start, endsAt: ends, work: empty), .allDone)
        // Only the comic left, or only jobs left: keep going.
        XCTAssertNil(NightMode.shouldEnd(now: date(1, 3, 3), startedAt: start, endsAt: ends,
                                         work: .init(runnableJobs: 0, nightlyPending: true)))
        XCTAssertNil(NightMode.shouldEnd(now: date(1, 3, 3), startedAt: start, endsAt: ends,
                                         work: .init(runnableJobs: 1, nightlyPending: false)))
        XCTAssertEqual(NightMode.Work(runnableJobs: -3, nightlyPending: false).runnableJobs, 0)
    }

    // MARK: Nightly comic

    func testNightlyPending() {
        let on = NightlyComicSettings(enabled: true, pageCount: 15, readyByHour: 7)
        let evening = date(1, 2, 22)
        let ends = date(1, 3, 7)
        // Off: never waits for it.
        XCTAssertFalse(NightMode.nightlyPending(settings: NightlyComicSettings(), state: .init(), now: evening,
                                                endsAt: ends, calendar: calendar))
        // On, evening start: tonight's comic starts at midnight, before night mode ends.
        XCTAssertTrue(NightMode.nightlyPending(settings: on, state: .init(), now: evening, endsAt: ends, calendar: calendar))
        // A missing model: can't run, so it doesn't hold night mode up.
        XCTAssertFalse(NightMode.nightlyPending(settings: on, state: .init(), now: evening, endsAt: ends,
                                                calendar: calendar, blocked: true))
        // Finished tonight: done.
        let done = NightlyComicState(lastFinishedAt: date(1, 3, 4))
        XCTAssertFalse(NightMode.nightlyPending(settings: on, state: done, now: date(1, 3, 4, 30), endsAt: ends, calendar: calendar))
        // Under way and not finished: pending.
        let running = NightlyComicState(currentComicID: UUID(), windowStart: date(1, 3, 0))
        XCTAssertTrue(NightMode.nightlyPending(settings: on, state: running, now: date(1, 3, 3), endsAt: ends, calendar: calendar))
        // Started in the morning after the ready-by hour with an early end: the next window opens after it ends.
        XCTAssertFalse(NightMode.nightlyPending(settings: on, state: .init(), now: date(1, 3, 8),
                                                endsAt: date(1, 3, 9), calendar: calendar))
        // Last night's comic finished doesn't count for tonight.
        let lastNight = NightlyComicState(lastFinishedAt: date(1, 2, 5))
        XCTAssertTrue(NightMode.nightlyPending(settings: on, state: lastNight, now: evening, endsAt: ends, calendar: calendar))
    }

    // MARK: Words

    func testStatusLineNeverNamesAJob() {
        XCTAssertEqual(NightMode.statusLine(work: .init(runnableJobs: 1, nightlyPending: false), paused: nil,
                                            nightlyWaitingForMidnight: false), "1 job left")
        XCTAssertEqual(NightMode.statusLine(work: .init(runnableJobs: 3, nightlyPending: true), paused: nil,
                                            nightlyWaitingForMidnight: true), "3 jobs left · the nightly comic starts at midnight")
        XCTAssertEqual(NightMode.statusLine(work: .init(runnableJobs: 0, nightlyPending: true), paused: nil,
                                            nightlyWaitingForMidnight: false), "The nightly comic is on")
        XCTAssertEqual(NightMode.statusLine(work: .init(runnableJobs: 0, nightlyPending: false), paused: nil,
                                            nightlyWaitingForMidnight: false), "Nothing left to do.")
        XCTAssertTrue(NightMode.statusLine(work: .init(runnableJobs: 2, nightlyPending: false), paused: .tooHot,
                                           nightlyWaitingForMidnight: false).hasPrefix("Paused: the phone is too warm"))
        XCTAssertTrue(NightMode.statusLine(work: .init(runnableJobs: 2, nightlyPending: false), paused: .lowBattery,
                                           nightlyWaitingForMidnight: false).contains("under 20%"))
    }

    func testPlainWords() {
        XCTAssertTrue(NightMode.leftAppNote.contains("Resumes when you open Hope"))
        XCTAssertTrue(NightMode.leftAppGIFNote.contains("when you open Hope"))
        XCTAssertTrue(NightMode.settingsFooter.contains("Night mode"))
        XCTAssertTrue(NightMode.settingsFooter.contains("charger"))
        XCTAssertTrue(NightMode.settingsFooter.contains("iOS doesn't let big picture jobs"))
        XCTAssertEqual(NightMode.endedLine(.morning), "Night mode ended for the morning.")
        XCTAssertEqual(NightMode.queuedJobsIdentifier, "com.grahamdeno.hope.queued-jobs")
        XCTAssertEqual(NightMode.defaultEndHour, 7)
    }
}

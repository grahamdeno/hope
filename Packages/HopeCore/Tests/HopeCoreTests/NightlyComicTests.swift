import XCTest
@testable import HopeCore

final class NightlyComicTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private var settings: NightlyComicSettings {
        NightlyComicSettings(enabled: true, pageCount: 15, readyByHour: 7)
    }

    // MARK: Settings

    func testSettingsClamp() {
        let wide = NightlyComicSettings(enabled: true, pageCount: 99, readyByHour: 25).normalized
        XCTAssertEqual(wide.pageCount, Comics.maxPages)
        XCTAssertEqual(wide.readyByHour, 23)
        let narrow = NightlyComicSettings(enabled: true, pageCount: 0, readyByHour: -1).normalized
        XCTAssertEqual(narrow.pageCount, 1)
        XCTAssertEqual(narrow.readyByHour, 0)
        XCTAssertGreaterThanOrEqual(Comics.maxPages, NightlyComic.defaultPageCount)
        XCTAssertEqual(NightlyComic.capPanels(6), 4)
        XCTAssertEqual(NightlyComic.capPanels(1), 1)
        XCTAssertEqual(NightlyComic.capPanels(0), 1)
    }

    // MARK: Scheduling

    func testNextBeginDateAroundMidnight() {
        // Evening: wait until midnight.
        let evening = date(1, 2, 23, 15)
        XCTAssertEqual(NightlyComic.nextBeginDate(now: evening, calendar: calendar, readyByHour: 7),
                       date(1, 3, 0))
        // Already past midnight, still before 7 AM: start as soon as the system allows.
        let night = date(1, 3, 1, 10)
        XCTAssertEqual(NightlyComic.nextBeginDate(now: night, calendar: calendar, readyByHour: 7), night)
        // After the ready-by hour: next midnight.
        XCTAssertEqual(NightlyComic.nextBeginDate(now: date(1, 3, 8), calendar: calendar, readyByHour: 7),
                       date(1, 4, 0))
        // Just before 7 AM is still this morning's window.
        let window = NightlyComic.workWindow(now: date(1, 3, 6, 59), calendar: calendar, readyByHour: 7)
        XCTAssertEqual(window.start, date(1, 3, 0))
        XCTAssertEqual(window.readyBy, date(1, 3, 7))
        XCTAssertTrue(window.contains(date(1, 3, 0)))
        XCTAssertTrue(window.contains(date(1, 3, 6, 59)))
        XCTAssertFalse(window.contains(date(1, 3, 7)))
    }

    func testDecideStartResumeSkipAndWait() {
        let night = date(1, 3, 1)
        let morning = date(1, 3, 8)
        let ready = { (charging: Bool, thermal: NightlyComic.ThermalBand, chat: Bool, picture: Bool,
                       state: NightlyComicState, now: Date, finish: Bool) in
            NightlyComic.decide(settings: self.settings, state: state, now: now, calendar: self.calendar,
                                charging: charging, thermal: thermal, chatReady: chat, pictureReady: picture,
                                finishNow: finish)
        }

        XCTAssertEqual(ready(true, .nominal, true, true, NightlyComicState(), night, false), .start)
        // Off.
        var off = settings
        off.enabled = false
        XCTAssertEqual(NightlyComic.decide(settings: off, state: NightlyComicState(), now: night, calendar: calendar,
                                           charging: true, thermal: .nominal, chatReady: true, pictureReady: true), .skip)
        // Already finished this window.
        let done = NightlyComicState(windowStart: date(1, 3, 0), lastFinishedAt: date(1, 3, 4))
        XCTAssertEqual(ready(true, .nominal, true, true, done, night, false), .skip)
        // After 7 AM, no unfinished comic: don't start a new one.
        XCTAssertEqual(ready(true, .nominal, true, true, NightlyComicState(), morning, false), .skip)
        // Finish now also doesn't start a second comic.
        XCTAssertEqual(ready(true, .nominal, true, true, NightlyComicState(), morning, true), .skip)

        let id = UUID()
        let open = NightlyComicState(currentComicID: id, windowStart: date(1, 3, 0))
        XCTAssertEqual(ready(true, .nominal, true, true, open, night, false), .resume(id))
        // Still resumes after 7 AM (and Finish now may run on battery).
        XCTAssertEqual(ready(true, .nominal, true, true, open, morning, false), .resume(id))
        XCTAssertEqual(ready(false, .nominal, true, true, open, morning, true), .resume(id))

        XCTAssertEqual(ready(false, .nominal, true, true, NightlyComicState(), night, false), .wait(.noCharger))
        XCTAssertEqual(ready(true, .serious, true, true, NightlyComicState(), night, false), .wait(.tooHot))
        XCTAssertEqual(ready(true, .critical, true, true, NightlyComicState(), night, true), .wait(.tooHot))
        XCTAssertEqual(ready(true, .nominal, false, true, NightlyComicState(), night, false), .wait(.missingModel))
        XCTAssertEqual(ready(true, .nominal, true, false, NightlyComicState(), night, false), .wait(.missingModel))
        XCTAssertEqual(NightlyComic.pauseReason(charging: false, thermal: .fair), .noCharger)
        XCTAssertEqual(NightlyComic.pauseReason(charging: true, thermal: .serious), .tooHot)
        XCTAssertNil(NightlyComic.pauseReason(charging: true, thermal: .fair))
    }

    func testUnfinishedNoticeAfterReadyBy() {
        let id = UUID()
        var state = NightlyComicState(currentComicID: id, windowStart: date(1, 3, 0))
        XCTAssertFalse(NightlyComic.shouldPostUnfinished(settings: settings, state: state, now: date(1, 3, 6, 59), calendar: calendar))
        XCTAssertTrue(NightlyComic.shouldPostUnfinished(settings: settings, state: state, now: date(1, 3, 7), calendar: calendar))
        state.unfinishedNoticePosted = true
        XCTAssertFalse(NightlyComic.shouldPostUnfinished(settings: settings, state: state, now: date(1, 3, 8), calendar: calendar))
        state.unfinishedNoticePosted = false
        state.lastFinishedAt = date(1, 3, 6)
        XCTAssertFalse(NightlyComic.shouldPostUnfinished(settings: settings, state: state, now: date(1, 3, 8), calendar: calendar))
        XCTAssertEqual(NightlyComic.unfinishedNotice(.outOfTime), "Your comic isn't finished yet")
        XCTAssertEqual(NightlyComic.readyNotice(), "Your comic is ready")
    }

    // MARK: Premise (neutral wording only)

    func testPremiseInstructionChainsInputs() {
        let text = NightlyComic.premiseInstruction(
            lastPremise: "They take a walk at dusk and stop at a cafe.",
            liked: ["red coat, garden path", "lamp light, window seat"],
            conversation: "He: That walk was nice.\nShe: We should go back tomorrow.",
            memories: ["He likes quiet evenings.", "They have a usual cafe."]
        )
        XCTAssertTrue(text.contains("They take a walk at dusk and stop at a cafe."))
        XCTAssertTrue(text.contains("red coat, garden path"))
        XCTAssertTrue(text.contains("lamp light, window seat"))
        XCTAssertTrue(text.contains("That walk was nice."))
        XCTAssertTrue(text.contains("He likes quiet evenings."))
        XCTAssertTrue(text.contains("adult over 18"))
        XCTAssertTrue(text.contains("never mention or show his children"))
        XCTAssertFalse(text.contains("PREMISE:"), "the instruction itself is not a sample premise label in the output sense")
        // The instruction mentions "Reply with only the premise" — that's fine.
    }

    func testParsePremiseAndBriefs() {
        XCTAssertEqual(NightlyComic.parsePremise("  PREMISE: They meet at the usual cafe.  "),
                       "They meet at the usual cafe.")
        let long = String(repeating: "word ", count: 400)
        XCTAssertLessThanOrEqual(NightlyComic.parsePremise(long).count, 800)
        let brief = NightlyComic.conversationBrief(messages: [
            ("user", "   "),
            ("user", "How was the walk?"),
            ("assistant", "Quiet, and the lights were on at the cafe."),
        ])
        XCTAssertTrue(brief.contains("He: How was the walk?"))
        XCTAssertTrue(brief.contains("She: Quiet, and the lights were on at the cafe."))
        XCTAssertFalse(brief.contains("He:    "))
        let liked = NightlyComic.likedBrief(["red coat, garden path", "", "lamp light"], limit: 1)
        XCTAssertEqual(liked, "red coat, garden path")
    }

    // MARK: Completeness and resume

    func testPageCountCompletenessAndResumeKeepsFinishedPages() {
        func page(scenes: [String], files: [String?]) -> Comics.Page {
            var page = Comics.Page(layout: Comics.layout(panels: scenes.count))
            for i in scenes.indices {
                page.panels[i].scene = scenes[i]
                page.panels[i].fileName = files[i]
            }
            return page
        }
        // Mid-job: first 2 of 4 pages drawn, later pages not written yet.
        var pages = [
            page(scenes: ["SCENE_A", "SCENE_B"], files: ["a.png", "b.png"]),
            page(scenes: ["SCENE_C", "SCENE_D"], files: ["c.png", "d.png"]),
            Comics.Page(layout: .four),
            Comics.Page(layout: .four),
        ]
        XCTAssertEqual(Comics.unwrittenPages(pages), [2, 3])
        XCTAssertEqual(ComicNext.action(pages: pages, coverDrawn: true), .write)
        XCTAssertFalse(NightlyComic.isComplete(pages: pages, coverDrawn: true, expectedPages: 4))
        // Finished pages are untouched when later pages are still empty.
        XCTAssertEqual(pages[0].panels.map(\.fileName), ["a.png", "b.png"])
        XCTAssertEqual(pages[1].panels.map(\.fileName), ["c.png", "d.png"])

        // Written but not drawn: resume draws only the missing pictures.
        pages[2] = page(scenes: ["SCENE_E", "SCENE_F", "SCENE_G", "SCENE_H"], files: [nil, nil, nil, nil])
        pages[3] = page(scenes: ["SCENE_I", "SCENE_J", "SCENE_K", "SCENE_L"], files: [nil, nil, nil, nil])
        XCTAssertEqual(Comics.unwrittenPages(pages), [])
        XCTAssertEqual(ComicNext.action(pages: pages, coverDrawn: true), .draw)
        XCTAssertFalse(NightlyComic.isComplete(pages: pages, coverDrawn: false, expectedPages: 4))

        // All 4 pages written and drawn, plus the cover.
        pages[2] = page(scenes: ["SCENE_E", "SCENE_F", "SCENE_G", "SCENE_H"], files: ["e.png", "f.png", "g.png", "h.png"])
        pages[3] = page(scenes: ["SCENE_I", "SCENE_J", "SCENE_K", "SCENE_L"], files: ["i.png", "j.png", "k.png", "l.png"])
        XCTAssertEqual(ComicNext.action(pages: pages, coverDrawn: true), .nothing)
        XCTAssertTrue(NightlyComic.isComplete(pages: pages, coverDrawn: true, expectedPages: 4))
        // Too few pages is not complete, even if those pages are done.
        XCTAssertFalse(NightlyComic.isComplete(pages: Array(pages.prefix(3)), coverDrawn: true, expectedPages: 4))
    }

    func testNightlyOutlineCapsPanelsAndFillsFifteenPages() {
        let lines = (1...12).map { "PAGE \($0) | PANELS: 6 | SUMMARY: Beat \($0)" }.joined(separator: "\n")
        let outline = Comics.parseOutline("TITLE: Evening walk\n" + lines, pageCount: 15, maxPanelsPerPage: NightlyComic.maxPanelsPerPage)
        XCTAssertEqual(outline.pages.count, 15)
        XCTAssertTrue(outline.pages.prefix(12).allSatisfy { $0.panels == 4 })
        XCTAssertTrue(outline.pages.suffix(3).allSatisfy { $0.panels == 4 && $0.summary.isEmpty })
        // Manual comics still allow six.
        let manual = Comics.parseOutline("PAGE 1 | PANELS: 6 | SUMMARY: Open\n", pageCount: 1)
        XCTAssertEqual(manual.pages.first?.panels, 6)
    }

    func testDurationFitsANight() {
        let duration = NightlyComic.estimatedDuration(pageCount: 15)
        // 15 pages × 4 panels + cover, at ~80 s, plus writing: a bit over an hour, under a full night.
        XCTAssertGreaterThan(duration, 3600)
        XCTAssertLessThan(duration, 6 * 3600)
        XCTAssertTrue(NightlyComic.durationLabel(pageCount: 15).contains("hour"))
    }
}

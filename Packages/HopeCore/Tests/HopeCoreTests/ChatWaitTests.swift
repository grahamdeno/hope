import XCTest
@testable import HopeCore

final class ChatWaitTests: XCTestCase {
    func testQuietWhileQuick() {
        XCTAssertNil(ChatWait.line(.loadingModel, elapsed: 1))
        XCTAssertNil(ChatWait.line(.reading, elapsed: 3.9))
    }

    func testEveryStageNamesItselfAndTheClock() {
        let stages: [ChatStage] = [.starting, .finishingOtherWork, .preparing("the picture model"),
                                   .waitingForPicture(letGo: true), .waitingForPicture(letGo: false), .loadingModel, .reading, .coolingDown]
        for stage in stages {
            let text = ChatWait.line(stage, elapsed: 75)
            XCTAssertNotNil(text, "\(stage)")
            XCTAssertTrue(text!.contains("1:15"), text!)
        }
        XCTAssertTrue(ChatWait.line(.loadingModel, elapsed: 30)!.hasPrefix("Loading her model"))
        XCTAssertTrue(ChatWait.line(.preparing("the picture model"), elapsed: 30)!.contains("the picture model"))
    }

    func testReadingShowsProgressAndColdNote() {
        let early = ChatWait.line(.reading, elapsed: 10, readDone: 1024, readTotal: 5000)!
        XCTAssertTrue(early.contains("1,024 of 5,000"), early)
        XCTAssertFalse(early.contains("first reply"))
        let late = ChatWait.line(.reading, elapsed: 60, readDone: 2048, readTotal: 5000)!
        XCTAssertTrue(late.contains("first reply after opening Hope"), late)
    }

    func testLimits() {
        XCTAssertNil(ChatWait.limit(.loadingModel))
        XCTAssertNil(ChatWait.limit(.reading))
        XCTAssertEqual(ChatWait.limit(.finishingOtherWork), 170)
        XCTAssertEqual(ChatWait.limit(.waitingForPicture(letGo: false)), 180)
        XCTAssertEqual(ChatWait.limit(.waitingForPicture(letGo: true)), 900)
        XCTAssertEqual(ChatWait.limit(.preparing("x")), 900)
        XCTAssertFalse(ChatWait.stalled(.loadingModel, elapsed: 10_000))
        XCTAssertFalse(ChatWait.stalled(.finishingOtherWork, elapsed: 170))
        XCTAssertTrue(ChatWait.stalled(.finishingOtherWork, elapsed: 171))
        XCTAssertTrue(ChatWait.stalled(.preparing("x"), elapsed: 901))
    }

    func testStalledMessagesAreNeverEmpty() {
        for stage in [ChatStage.starting, .finishingOtherWork, .preparing("the picture model"), .waitingForPicture(letGo: false), .loadingModel, .reading, .coolingDown] {
            XCTAssertFalse(ChatWait.stalledMessage(stage).isEmpty)
        }
        XCTAssertTrue(ChatWait.stalledMessage(.preparing("the picture model")).contains("Download and prepare new models"))
    }

    func testPrefillProgress() {
        let p = PrefillProgress()
        XCTAssertNil(p.snapshot())
        p.begin(total: 5000, done: 100)
        XCTAssertEqual(p.snapshot()?.done, 100)
        p.advance(to: 612)
        XCTAssertEqual(p.snapshot()?.done, 612)
        XCTAssertEqual(p.snapshot()?.total, 5000)
        p.clear()
        XCTAssertNil(p.snapshot())
    }

    func testWaitCardStaysQuietAtFirstThenNamesEveryStage() {
        XCTAssertNil(ChatWait.card(.loadingModel, elapsed: 1))
        let stages: [ChatStage] = [.starting, .finishingOtherWork, .preparing("WHAT_A"), .waitingForPicture(letGo: true),
                                   .waitingForPicture(letGo: false), .loadingModel, .reading, .coolingDown, .thinkingDeeper]
        for stage in stages {
            let card = ChatWait.card(stage, elapsed: 75)
            XCTAssertNotNil(card)
            XCTAssertFalse(card!.title.isEmpty)
            XCTAssertTrue(card!.detail.contains("1:15"))
            XCTAssertFalse(card!.title.lowercased().contains("model"))
        }
    }

    func testWaitCardForWakingUpSaysHeCanKeepTyping() {
        let card = ChatWait.card(.loadingModel, elapsed: 30)!
        XCTAssertEqual(card.title, "Waking her up")
        XCTAssertTrue(card.hint!.contains("keep typing"))
    }

    func testWaitCardForReadingShowsProgressAndExplainsALongRead() {
        let early = ChatWait.card(.reading, elapsed: 10, readDone: 1024, readTotal: 5000)!
        XCTAssertTrue(early.detail.contains("of"))
        XCTAssertNil(early.hint)
        XCTAssertNotNil(ChatWait.card(.reading, elapsed: 60, readDone: 2048, readTotal: 5000)!.hint)
    }
}

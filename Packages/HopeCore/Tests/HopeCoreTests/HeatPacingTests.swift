import XCTest
@testable import HopeCore

final class HeatPacingTests: XCTestCase {
    func testWaitsOnlyWhenSeriouslyHotOrWorse() {
        XCTAssertFalse(HeatPacing.shouldWait(.nominal))
        XCTAssertFalse(HeatPacing.shouldWait(.fair))
        XCTAssertTrue(HeatPacing.shouldWait(.serious))
        XCTAssertTrue(HeatPacing.shouldWait(.critical))
    }

    func testNeverWaitsPastTheLimit() {
        XCTAssertTrue(HeatPacing.keepWaiting(.critical, waited: 60))
        XCTAssertFalse(HeatPacing.keepWaiting(.critical, waited: HeatPacing.maxWait))
        XCTAssertFalse(HeatPacing.keepWaiting(.fair, waited: 0))
    }

    func testCoolingIsNotCalledStuckBeforeTheWaitEnds() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertNil(PictureProgress.stalled(.cooling, since: start, firstLoad: false, now: start.addingTimeInterval(HeatPacing.maxWait)))
        XCTAssertNotNil(PictureProgress.stalled(.cooling, since: start, firstLoad: false, now: start.addingTimeInterval(HeatPacing.maxWait + 120)))
    }

    func testCoolingNeverBlamesThePhotoModel() {
        XCTAssertFalse(PictureStall.blamesModel(.cooling))
        XCTAssertTrue(PictureProgress.text(.cooling, elapsed: 65, firstLoad: false).hasPrefix("Waiting for the phone to cool down"))
    }

    // MARK: ChatHeat

    func testCoolPhoneChatsAtFullSpeed() {
        let plan = ChatHeat.plan(.nominal)
        XCTAssertTrue(plan.useDraft)
        XCTAssertEqual(plan.tokenPause, 0)
        XCTAssertNil(plan.replyCap)
        XCTAssertFalse(plan.waitFirst)
        XCTAssertNil(plan.chunkTokens)
        XCTAssertFalse(ChatHeat.restDue(produced: 1000, lastRestAt: 0, plan: plan))
        XCTAssertEqual(ChatHeat.replyTokens(512, heat: .nominal), 512)
    }

    func testWarmPhonePacesGentlyWithoutCutting() {
        let fair = ChatHeat.plan(.fair)
        XCTAssertTrue(fair.useDraft)
        XCTAssertGreaterThan(fair.tokenPause, 0)
        XCTAssertNil(fair.replyCap)
        XCTAssertFalse(fair.waitFirst)
        XCTAssertEqual(ChatHeat.replyTokens(512, heat: .fair), 512)
        XCTAssertFalse(ChatHeat.restDue(produced: 119, lastRestAt: 0, plan: fair))
        XCTAssertTrue(ChatHeat.restDue(produced: 120, lastRestAt: 0, plan: fair))
        let serious = ChatHeat.plan(.serious)
        XCTAssertGreaterThan(serious.chunkRest, fair.chunkRest)
        XCTAssertLessThan(serious.chunkTokens!, fair.chunkTokens!)
        XCTAssertGreaterThan(ChatHeat.plan(.critical).chunkRest, serious.chunkRest)
    }

    func testHotPhoneDropsDraftPacesAndCaps() {
        let serious = ChatHeat.plan(.serious)
        XCTAssertFalse(serious.useDraft)
        XCTAssertGreaterThan(serious.tokenPause, 0)
        XCTAssertFalse(serious.waitFirst)
        XCTAssertLessThan(ChatHeat.replyTokens(512, heat: .serious), 512)
        XCTAssertEqual(ChatHeat.replyTokens(100, heat: .serious), 100)
        let critical = ChatHeat.plan(.critical)
        XCTAssertTrue(critical.waitFirst)
        XCTAssertGreaterThan(critical.tokenPause, serious.tokenPause)
        XCTAssertLessThan(ChatHeat.replyTokens(512, heat: .critical), ChatHeat.replyTokens(512, heat: .serious))
    }

    func testCriticalWaitIsBounded() {
        XCTAssertTrue(ChatHeat.keepWaiting(.critical, waited: 10))
        XCTAssertFalse(ChatHeat.keepWaiting(.critical, waited: ChatHeat.maxCoolWait + 1))
        XCTAssertFalse(ChatHeat.keepWaiting(.serious, waited: 0))
    }

    // MARK: IdlePrep

    func testIdlePrepNeedsACoolPhone() {
        for heat in [ModelUpdates.Heat.fair, .serious, .critical] {
            XCTAssertFalse(IdlePrep.allowed(.text, heat: heat, charging: true, dueIn: 60))
            XCTAssertFalse(IdlePrep.allowed(.photo, heat: heat, charging: true, dueIn: 60))
        }
    }

    func testIdlePhotoOnlyOnTheCharger() {
        XCTAssertFalse(IdlePrep.allowed(.photo, heat: .nominal, charging: false, dueIn: 60))
        XCTAssertTrue(IdlePrep.allowed(.photo, heat: .nominal, charging: true, dueIn: 6 * 3600))
    }

    func testIdleTextOffChargerOnlyCloseToDue() {
        XCTAssertFalse(IdlePrep.allowed(.text, heat: .nominal, charging: false, dueIn: 3 * 3600))
        XCTAssertTrue(IdlePrep.allowed(.text, heat: .nominal, charging: false, dueIn: 20 * 60))
        XCTAssertTrue(IdlePrep.allowed(.text, heat: .nominal, charging: true, dueIn: 3 * 3600))
        XCTAssertFalse(IdlePrep.allowed(.text, heat: .nominal, charging: true, dueIn: -1))
    }
}

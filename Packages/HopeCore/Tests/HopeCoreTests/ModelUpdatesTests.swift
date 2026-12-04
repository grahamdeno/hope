import XCTest
@testable import HopeCore

final class ModelUpdatesTests: XCTestCase {
    func testFirstInstallIsNeverHeldBack() {
        XCTAssertEqual(ModelUpdates.prepareGate(update: false, mode: .off, heat: .fair, charging: false, prepareNow: false), .go)
    }

    func testUpdatePreparesOnlyWhenChargingAndCool() {
        let mode = ModelUpdates.Mode.downloadAndPrepare
        XCTAssertEqual(ModelUpdates.prepareGate(update: true, mode: mode, heat: .nominal, charging: false, prepareNow: false), .waitForCharger)
        XCTAssertEqual(ModelUpdates.prepareGate(update: true, mode: mode, heat: .nominal, charging: true, prepareNow: false), .go)
        XCTAssertEqual(ModelUpdates.prepareGate(update: true, mode: mode, heat: .fair, charging: true, prepareNow: false), .go)
        XCTAssertEqual(ModelUpdates.prepareGate(update: true, mode: mode, heat: .serious, charging: true, prepareNow: false), .waitToCool)
    }

    func testDownloadOnlyAndOffWaitForPrepareNow() {
        for mode in [ModelUpdates.Mode.downloadOnly, .off] {
            XCTAssertEqual(ModelUpdates.prepareGate(update: true, mode: mode, heat: .nominal, charging: true, prepareNow: false), .waitForTap)
            XCTAssertEqual(ModelUpdates.prepareGate(update: true, mode: mode, heat: .nominal, charging: false, prepareNow: true), .go)
        }
    }

    func testPrepareNowNeverRunsOnAHotPhone() {
        XCTAssertEqual(ModelUpdates.prepareGate(update: true, mode: .downloadAndPrepare, heat: .critical, charging: true, prepareNow: true), .waitToCool)
        XCTAssertEqual(ModelUpdates.prepareGate(update: false, mode: .off, heat: .serious, charging: false, prepareNow: true), .waitToCool)
        XCTAssertTrue(ModelUpdates.shouldPause(heat: .serious))
        XCTAssertFalse(ModelUpdates.shouldPause(heat: .fair))
    }

    func testNewReleaseComparesTags() {
        XCTAssertTrue(ModelUpdates.isNewRelease(latest: "TAG_B", installed: "TAG_A"))
        XCTAssertTrue(ModelUpdates.isNewRelease(latest: "TAG_B", installed: nil))
        XCTAssertFalse(ModelUpdates.isNewRelease(latest: "TAG_A", installed: " TAG_A "))
        XCTAssertFalse(ModelUpdates.isNewRelease(latest: nil, installed: "TAG_A"))
        XCTAssertFalse(ModelUpdates.isNewRelease(latest: "  ", installed: "TAG_A"))
    }

    func testSpaceCheckNeedsTwiceTheDownloadPlusHeadroom() {
        let gb: Int64 = 1 << 30
        XCTAssertEqual(ModelUpdates.spaceNeeded(downloadBytes: 3 * gb), 7 * gb)
        XCTAssertTrue(ModelUpdates.hasRoom(free: 7 * gb, downloadBytes: 3 * gb))
        XCTAssertFalse(ModelUpdates.hasRoom(free: 7 * gb - 1, downloadBytes: 3 * gb))
        XCTAssertNil(ModelUpdates.spaceProblem(free: 8 * gb, downloadBytes: 3 * gb))
        XCTAssertNotNil(ModelUpdates.spaceProblem(free: 2 * gb, downloadBytes: 3 * gb))
    }

    func testModeFollowsTheOlderSwitchUntilChosen() {
        XCTAssertEqual(ModelUpdates.Mode.stored(nil, legacyAutoPrep: true), .downloadAndPrepare)
        XCTAssertEqual(ModelUpdates.Mode.stored(nil, legacyAutoPrep: false), .off)
        XCTAssertEqual(ModelUpdates.Mode.stored("downloadOnly", legacyAutoPrep: false), .downloadOnly)
        XCTAssertEqual(ModelUpdates.Mode.stored("bogus", legacyAutoPrep: false), .off)
        XCTAssertFalse(ModelUpdates.Mode.off.downloadsOnItsOwn)
        XCTAssertTrue(ModelUpdates.Mode.downloadOnly.downloadsOnItsOwn)
    }

    func testPhotoHeadlineIsInstalledOrUpdateAvailable() {
        XCTAssertEqual(ModelUpdates.photoHeadline(.ready, checked: true), "Installed, up to date")
        XCTAssertEqual(ModelUpdates.photoHeadline(.ready, checked: false), "Installed")
        XCTAssertEqual(ModelUpdates.photoHeadline(.updateReady(1), checked: true), "Update available")
        XCTAssertEqual(ModelUpdates.photoHeadline(.notInstalled, checked: true), "Not installed")
    }

    func testEachCardStatusHasOneButton() {
        XCTAssertEqual(ModelUpdates.primaryAction(.notInstalled), .download)
        XCTAssertEqual(ModelUpdates.primaryAction(.updateReady(1)), .update)
        XCTAssertEqual(ModelUpdates.primaryAction(.downloading(0.4)), .stop)
        XCTAssertEqual(ModelUpdates.primaryAction(.preparing), .stop)
        XCTAssertEqual(ModelUpdates.primaryAction(.waiting(.waitForCharger)), .prepareNow)
        XCTAssertEqual(ModelUpdates.primaryAction(.waiting(.waitForTap)), .prepareNow)
        XCTAssertEqual(ModelUpdates.primaryAction(.waiting(.waitToCool)), .stop)
        XCTAssertEqual(ModelUpdates.primaryAction(.failed("x")), .retry)
        XCTAssertEqual(ModelUpdates.primaryAction(.ready), .none)
        XCTAssertEqual(ModelUpdates.CardStatus.downloading(0.424).words, "Downloading 42%")
    }
}

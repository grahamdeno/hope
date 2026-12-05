import XCTest
@testable import HopeCore

final class ModelGuideTests: XCTestCase {
    private func chat(_ download: ModelGuide.DownloadPhase, chosen: Bool = false, loaded: Bool = false, replied: Bool = false) -> [ModelGuide.Step] {
        ModelGuide.chatSteps(.init(name: "MODEL_A", sizeText: "4 GB", download: download, isChosen: chosen,
                                   loadedSinceSwitch: loaded, repliedSinceSwitch: replied))
    }

    private func marks(_ steps: [ModelGuide.Step]) -> [ModelGuide.Mark] { steps.map(\.mark) }

    func testChatStartsWithDownload() {
        let steps = chat(.missing)
        XCTAssertEqual(steps.map(\.id), ["download", "checksum", "switch", "load", "test"])
        XCTAssertEqual(marks(steps), [.now, .todo, .todo, .todo, .todo])
        XCTAssertEqual(steps[0].action, .download)
        XCTAssertFalse(ModelGuide.isComplete(steps))
    }

    func testChatDownloadingOffersStop() {
        let steps = chat(.downloading(0.42, "Part 1 of 3"))
        XCTAssertEqual(steps[0].action, .stop)
        XCTAssertTrue(steps[0].detail.hasPrefix("42% · Part 1 of 3"))
    }

    func testChatCheckingTicksDownloadOnly() {
        XCTAssertEqual(marks(chat(.checking)), [.done, .now, .todo, .todo, .todo])
    }

    func testChatFailedOffersRetry() {
        let steps = chat(.failed("FAIL_A."))
        XCTAssertEqual(steps[0].mark, .failed)
        XCTAssertEqual(steps[0].action, .retry)
    }

    func testDownloadedButNotChosenAsksToSwitch() {
        let steps = chat(.ready)
        XCTAssertEqual(marks(steps), [.done, .done, .now, .todo, .todo])
        XCTAssertEqual(steps[2].action, .use)
    }

    func testChosenWaitsForFirstReply() {
        let steps = chat(.ready, chosen: true)
        XCTAssertEqual(marks(steps), [.done, .done, .done, .now, .todo])
        XCTAssertEqual(steps[3].action, .gotIt)
    }

    func testLoadedWaitsForReplyToFinish() {
        XCTAssertEqual(marks(chat(.ready, chosen: true, loaded: true)), [.done, .done, .done, .done, .now])
    }

    func testChatCompleteOnlyAfterAReply() {
        let steps = chat(.ready, chosen: true, loaded: true, replied: true)
        XCTAssertTrue(ModelGuide.isComplete(steps))
        XCTAssertEqual(ModelGuide.progress(steps).current, 5)
    }

    /// A proof from before the download never ticks the last steps.
    func testProofDoesNotCountUntilChosenAndDownloaded() {
        XCTAssertEqual(marks(chat(.downloading(0.5, nil), chosen: true, loaded: true, replied: true)), [.now, .todo, .todo, .todo, .todo])
    }

    private func photo(_ phase: ModelGuide.PhotoPhase, active: Bool = false, drew: Bool = false,
                       shapes: ModelGuide.ExtraPhase? = nil) -> [ModelGuide.Step] {
        ModelGuide.photoSteps(.init(name: "MODEL_B", phase: phase, isActive: active, drewSinceInstall: drew, shapes: shapes))
    }

    func testPhotoAvailable() {
        let steps = photo(.available)
        XCTAssertEqual(steps.map(\.id), ["download", "checksum", "prepare", "switch", "test"])
        XCTAssertEqual(marks(steps), [.now, .todo, .todo, .todo, .todo])
        XCTAssertEqual(steps[0].action, .download)
    }

    func testPhotoWaitingForChargerOffersPrepareNow() {
        let steps = photo(.waiting("Downloaded. Prepares when charging"))
        XCTAssertEqual(marks(steps), [.done, .done, .waiting, .todo, .todo])
        XCTAssertEqual(steps[2].action, .prepareNow)
    }

    func testPhotoPreparing() {
        XCTAssertEqual(marks(photo(.preparing(nil))), [.done, .done, .now, .todo, .todo])
    }

    func testInstalledAsksForARealPhotoNotATestRender() {
        let steps = photo(.installed, active: true)
        XCTAssertEqual(marks(steps), [.done, .done, .done, .done, .now])
        XCTAssertEqual(steps[4].action, .gotIt)
        XCTAssertTrue(steps[4].detail.contains("nothing is drawn just to test it"))
    }

    func testPhotoCompleteAfterFirstPhoto() {
        XCTAssertTrue(ModelGuide.isComplete(photo(.installed, active: true, drew: true)))
    }

    func testShapesNeverHoldTheGuideOpen() {
        let steps = photo(.installed, active: true, drew: true, shapes: .missing)
        XCTAssertEqual(steps.last?.id, "shapes")
        XCTAssertEqual(steps.last?.mark, .waiting)
        XCTAssertTrue(ModelGuide.isComplete(steps))
        XCTAssertEqual(ModelGuide.progress(steps).total, 5)
    }

    func testPhotoFailureOffersRetry() {
        let steps = photo(.failed("FAIL_B."))
        XCTAssertEqual(steps[0].mark, .failed)
        XCTAssertEqual(steps[0].action, .retry)
    }

    func testWrenTwoIsAnnounced() {
        XCTAssertTrue(ModelGuide.newChatModelIDs.allSatisfy { id in HostedCatalog.all.contains { $0.id == id } })
    }
}

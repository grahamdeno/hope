import XCTest
@testable import HopeCore

final class ModelAutoFetchTests: XCTestCase {
    func testSwitchOffFetchesNothing() {
        var inventory = ModelAutoFetch.Inventory()
        inventory.chatReady = false
        inventory.characterReady = false
        inventory.visionReady = false
        XCTAssertNil(ModelAutoFetch.next(inventory, enabled: false))
        XCTAssertTrue(ModelAutoFetch.queue(inventory, enabled: false).isEmpty)
    }

    func testNewModelsDownloadWithoutChangingThePhotoModel() {
        let inventory = ModelAutoFetch.Inventory(
            chatReady: true, photoReady: true, activePhoto: "character",
            hostedID: "lunaris-1", hostedReady: false, draftWanted: true, draftReady: false,
            characterReady: false, shapePacksReady: false, visionReady: false,
            photoWarmed: false, chatWarmed: false, visionWarmed: false, repairPrivate: true
        )
        let steps = ModelAutoFetch.queue(inventory, enabled: true)
        XCTAssertEqual(steps, [
            .hostedChat("lunaris-1"), .draft, .character, .shapePacks, .vision,
        ])
        XCTAssertFalse(steps.contains(.warmPhoto))
        XCTAssertFalse(steps.contains(.warmChat))
        XCTAssertFalse(steps.contains(.warmVision))
        XCTAssertEqual(ModelAutoFetch.characterTag, "illustrated-v2-premium-e06")
        XCTAssertEqual(ModelAutoFetch.characterTag, CharacterModel.tag)
        XCTAssertFalse(steps.contains(.repairPrivate))
        var photo = inventory.activePhoto
        var current = inventory
        for step in steps {
            current = current.advanced(step)
            photo = current.activePhoto
        }
        XCTAssertEqual(photo, "character")
    }

    func testABrokenPrivateModelIsRepairedOnlyWhenItIsTheOneInUse() {
        let onCharacter = ModelAutoFetch.Inventory(activePhoto: "character", photoWarmed: true, chatWarmed: true, visionWarmed: true, repairPrivate: true)
        XCTAssertNil(ModelAutoFetch.next(onCharacter, enabled: true))
        let onPrivate = ModelAutoFetch.Inventory(activePhoto: "private", repairPrivate: true)
        XCTAssertEqual(ModelAutoFetch.next(onPrivate, enabled: true), .repairPrivate)
        XCTAssertEqual(onPrivate.advanced(.repairPrivate).activePhoto, "private")
    }

    func testTheChatAndPhotoModelsComeFirstWhenTheyAreMissing() {
        let inventory = ModelAutoFetch.Inventory(chatReady: false, photoReady: false, activePhoto: "wai17", characterReady: false)
        XCTAssertEqual(Array(ModelAutoFetch.queue(inventory, enabled: true).prefix(2)), [.chatBase, .currentPhoto])
    }

    /// Files already on the phone, nothing warmed yet: opening Hope must not schedule a load.
    func testLaunchDoesNotLoadModelsJustToWarmThem() {
        XCTAssertFalse(ModelAutoFetch.warmupOnLaunch)
        let ready = ModelAutoFetch.Inventory(
            chatReady: true, photoReady: true, activePhoto: "wai17",
            hostedID: "wren-lunaris-1", hostedReady: true, draftWanted: true, draftReady: true,
            characterReady: true, shapePacksReady: true, visionReady: true,
            photoWarmed: false, chatWarmed: false, visionWarmed: false
        )
        XCTAssertNil(ModelAutoFetch.next(ready, enabled: true))
        XCTAssertTrue(ModelAutoFetch.queue(ready, enabled: true).isEmpty)
    }
}

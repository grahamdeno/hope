import XCTest
@testable import HopeCore

/// His report: the caption Generate button never became usable (build 16).
final class StudioReadinessTests: XCTestCase {
    func testGenerateRunsWhenThePictureModelIsReady() {
        XCTAssertNil(StudioReadiness.generate(description: "SCENE_A", picture: .ready, busy: nil))
    }

    func testEveryBlockSaysWhy() {
        XCTAssertEqual(StudioReadiness.generate(description: "  ", picture: .ready, busy: nil), .describe)
        XCTAssertEqual(StudioReadiness.generate(description: "SCENE_A", picture: .missing, busy: nil), .pictureModel(.missing))
        XCTAssertEqual(StudioReadiness.generate(description: "SCENE_A", picture: .ready, busy: "making a photo in the chat"),
                       .busy("making a photo in the chat"))
        let blocks: [StudioReadiness.Block] = [.describe, .chatModel, .visionModel, .busy("BUSY_A"), .pictureModel(.missing),
                                               .pictureModel(.checking), .pictureModel(.downloading(0.4)), .pictureModel(.failed("ERROR_A"))]
        for block in blocks { XCTAssertFalse(StudioReadiness.message(block).isEmpty) }
        XCTAssertTrue(StudioReadiness.offersDownload(.pictureModel(.missing)))
        XCTAssertTrue(StudioReadiness.offersDownload(.pictureModel(.failed("ERROR_A"))))
        XCTAssertFalse(StudioReadiness.offersDownload(.pictureModel(.downloading(0.5))))
        XCTAssertTrue(StudioReadiness.offersDownload(.chatModel))
    }

    func testPictureNeedsNoChatModel() {
        // Generating the picture doesn't wait on any chat model (Lexi, Stheno or the draft).
        XCTAssertNil(StudioReadiness.generate(description: "SCENE_A", picture: .ready, busy: nil))
        XCTAssertEqual(StudioReadiness.write(imported: false, description: "SCENE_A", chatReady: false, visionReady: false, busy: nil), .chatModel)
        XCTAssertNil(StudioReadiness.write(imported: false, description: "SCENE_A", chatReady: true, visionReady: false, busy: nil))
        XCTAssertEqual(StudioReadiness.write(imported: true, description: "", chatReady: true, visionReady: false, busy: nil), .visionModel)
    }
}

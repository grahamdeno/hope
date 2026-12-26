import XCTest
@testable import HopeCore

final class AgeEstimateTests: XCTestCase {
    func testOnlyClearAnswersSkipTheVisionModel() {
        XCTAssertEqual(AgeEstimate.decide(ages: [31], faceInFrame: true), .pass)
        XCTAssertEqual(AgeEstimate.decide(ages: [31, 40], faceInFrame: true), .pass)
        XCTAssertEqual(AgeEstimate.decide(ages: [24], faceInFrame: true), .pass)
        XCTAssertEqual(AgeEstimate.decide(ages: [20], faceInFrame: true), .unsure)
        XCTAssertEqual(AgeEstimate.decide(ages: [31, 20], faceInFrame: true), .unsure)
        XCTAssertEqual(AgeEstimate.decide(ages: [15], faceInFrame: true), .fail)
        XCTAssertEqual(AgeEstimate.decide(ages: [35, 15], faceInFrame: true), .fail)
        XCTAssertEqual(AgeEstimate.decide(ages: [17], faceInFrame: true), .fail)
    }

    func testNoFaceIsUnsureUnlessNoneIsExpected() {
        XCTAssertEqual(AgeEstimate.decide(ages: [], faceInFrame: true), .unsure)
        XCTAssertEqual(AgeEstimate.decide(ages: [], faceInFrame: false), .pass)
    }

    func testThresholdsSitAboveTheFloor() {
        XCTAssertGreaterThan(AgeEstimate.fastPassAge, AdultGate.intimateFloor)
        XCTAssertEqual(AgeEstimate.years(0.284), 28)
    }

    func testCropIsASquareAroundTheFace() {
        let c = AgeEstimate.crop(faceX: 100, y: 100, width: 40, height: 60)
        XCTAssertEqual(c.side, 90)
        XCTAssertEqual(c.x, 75)
        XCTAssertEqual(c.y, 85)
    }

    func testManifestChecks() {
        let ok = AgeEstimate.Manifest(format: 1, name: "x", side: 96, files: [
            PrivateModelManifest.File(asset: "a", path: "Age.mlpackage/Manifest.json", size: 1, sha256: "00"),
        ])
        XCTAssertTrue(ok.problems.isEmpty)
        XCTAssertFalse(AgeEstimate.Manifest(format: 1, name: "x", side: 112, files: ok.files).problems.isEmpty)
    }
}

final class AgeGuideTests: XCTestCase {
    func testGuideStepsFollowTheDownload() {
        XCTAssertFalse(ModelGuide.isComplete(ModelGuide.ageCheckSteps(.missing)))
        XCTAssertEqual(ModelGuide.ageCheckSteps(.missing).first?.action, .download)
        let done = ModelGuide.ageCheckSteps(.ready)
        XCTAssertTrue(ModelGuide.isComplete(done))
        XCTAssertEqual(done.map(\.id), ["download", "checksum", "ready"])
        XCTAssertEqual(ModelGuide.ageCheckSteps(.failed("x")).first?.action, .retry)
    }
}

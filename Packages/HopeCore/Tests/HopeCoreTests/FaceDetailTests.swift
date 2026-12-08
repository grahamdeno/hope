import XCTest
@testable import HopeCore

final class FaceDetailTests: XCTestCase {
    func testCropKeepsThePictureShapeAndContainsTheFace() throws {
        let face = CGRect(x: 400, y: 200, width: 100, height: 120)
        let crop = try XCTUnwrap(FaceDetail.crop(face: face, width: 832, height: 1216))
        XCTAssertEqual(Double(crop.width / crop.height), 832.0 / 1216.0, accuracy: 0.01)
        XCTAssertTrue(crop.contains(face))
        XCTAssertGreaterThanOrEqual(Double(crop.height), 120 * FaceDetail.context - 1)
    }

    func testCropStaysInsideThePicture() throws {
        let corner = CGRect(x: 0, y: 0, width: 80, height: 80)
        let crop = try XCTUnwrap(FaceDetail.crop(face: corner, width: 1024, height: 1024))
        XCTAssertEqual(crop.minX, 0)
        XCTAssertEqual(crop.minY, 0)
        let far = CGRect(x: 960, y: 960, width: 60, height: 60)
        let crop2 = try XCTUnwrap(FaceDetail.crop(face: far, width: 1024, height: 1024))
        XCTAssertLessThanOrEqual(crop2.maxX, 1024)
        XCTAssertLessThanOrEqual(crop2.maxY, 1024)
    }

    func testLandscapeCropIsWideEnough() throws {
        let face = CGRect(x: 600, y: 300, width: 90, height: 90)
        let crop = try XCTUnwrap(FaceDetail.crop(face: face, width: 1216, height: 832))
        XCTAssertEqual(Double(crop.width / crop.height), 1216.0 / 832.0, accuracy: 0.01)
        XCTAssertTrue(crop.contains(face))
    }

    func testNoPassForALargeOrTinyFace() {
        XCTAssertNil(FaceDetail.crop(face: CGRect(x: 200, y: 200, width: 400, height: 400), width: 1024, height: 1024))
        XCTAssertNil(FaceDetail.crop(face: CGRect(x: 200, y: 200, width: 8, height: 8), width: 1024, height: 1024))
        XCTAssertNil(FaceDetail.crop(face: CGRect(x: 200, y: 200, width: 50, height: 50), width: 0, height: 1024))
    }

    func testPicksTheLargestFace() {
        let small = CGRect(x: 0, y: 0, width: 40, height: 40)
        let big = CGRect(x: 100, y: 100, width: 90, height: 90)
        XCTAssertEqual(FaceDetail.pick([small, big]), big)
        XCTAssertNil(FaceDetail.pick([]))
    }

    func testFaceFromHeadPoints() throws {
        XCTAssertNil(FaceDetail.face(fromHeadPoints: [CGPoint(x: 10, y: 10)]))
        let box = try XCTUnwrap(FaceDetail.face(fromHeadPoints: [CGPoint(x: 100, y: 100), CGPoint(x: 140, y: 100), CGPoint(x: 120, y: 120)]))
        XCTAssertEqual(Double(box.width), 72, accuracy: 0.5)
        XCTAssertEqual(Double(box.midX), 120, accuracy: 0.5)
    }

    func testRedrawSteps() {
        XCTAssertEqual(FaceDetail.steps(stepCount: 20), 7)
        XCTAssertEqual(FaceDetail.steps(stepCount: 1), 1)
    }

    func testDetailPhaseNeverBlamesThePhotoModel() {
        XCTAssertFalse(PictureStall.blamesModel(.detailing(step: 2, of: 7)))
        XCTAssertFalse(PictureProgress.isAfterLastStep(.detailing(step: 2, of: 7)))
        XCTAssertTrue(PictureProgress.text(.detailing(step: 2, of: 7), elapsed: 3, firstLoad: false).hasPrefix("Refining details"))
    }

    func testHandBoxAndCrop() throws {
        XCTAssertNil(FaceDetail.hand(fromJoints: [CGPoint(x: 1, y: 1), CGPoint(x: 2, y: 2), CGPoint(x: 3, y: 3)]))
        let joints = [CGPoint(x: 500, y: 600), CGPoint(x: 540, y: 600), CGPoint(x: 520, y: 640), CGPoint(x: 510, y: 620)]
        let hand = try XCTUnwrap(FaceDetail.hand(fromJoints: joints))
        XCTAssertEqual(Double(hand.width), 50, accuracy: 0.5)
        let crop = try XCTUnwrap(FaceDetail.crop(hand: hand, width: 832, height: 1216))
        XCTAssertTrue(crop.contains(hand))
        XCTAssertEqual(Double(crop.width / crop.height), 832.0 / 1216.0, accuracy: 0.01)
    }

    func testDetailedStepsOnlyForXLWhenOn() {
        XCTAssertEqual(PhotoQuality.steps(base: 20, xl: true, enabled: true), 28)
        XCTAssertEqual(PhotoQuality.steps(base: 20, xl: true, enabled: false), 20)
        XCTAssertEqual(PhotoQuality.steps(base: 30, xl: false, enabled: true), 30)
        XCTAssertEqual(PhotoQuality.steps(base: 32, xl: true, enabled: true), 32)
    }

    func testHerCharacterModelRedrawsTheFaceHarder() {
        XCTAssertEqual(FaceDetail.strength(face: true, character: true), FaceDetail.characterFaceStrength)
        XCTAssertEqual(FaceDetail.strength(face: true, character: false), FaceDetail.strength)
        XCTAssertEqual(FaceDetail.strength(face: false, character: true), FaceDetail.strength)
        XCTAssertLessThanOrEqual(FaceDetail.characterFaceStrength, 0.6)
    }
}

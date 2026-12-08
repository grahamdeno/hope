import XCTest
@testable import HopeCore

/// GitHub's "latest" release in his models repository is often a dataset or chat release; only his own
/// photo model releases count as a photo model update. Placeholder tags only.
final class PrivateModelReleaseTests: XCTestCase {
    func testOnlyPhotoModelReleasesCountAsUpdates() {
        XCTAssertTrue(PrivateModelRelease.isPhotoModel(tag: "illustrated-v3", assetNames: ["manifest.json", "part-1"]))
        XCTAssertFalse(PrivateModelRelease.isPhotoModel(tag: "TAG_A", assetNames: ["faces.zip"]))
        XCTAssertFalse(PrivateModelRelease.isPhotoModel(tag: "chat-v2", assetNames: ["model.gguf"]))
    }

    func testRetiredAndTrainingReleasesAreNeverOffered() {
        XCTAssertFalse(PrivateModelRelease.isPhotoModel(tag: "wren-photo-v1", assetNames: ["manifest.json"]))
        XCTAssertFalse(PrivateModelRelease.isPhotoModel(tag: "hopechar-lora-2026-12-01", assetNames: ["manifest.json"]))
    }
}

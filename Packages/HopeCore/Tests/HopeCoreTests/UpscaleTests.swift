import XCTest
@testable import HopeCore

final class UpscaleTests: XCTestCase {
    private func check(_ length: Int) {
        let spans = Upscale.spans(length: length)
        XCTAssertFalse(spans.isEmpty, "\(length)")
        XCTAssertEqual(spans.first?.keepStart, 0)
        XCTAssertEqual(spans.last?.keepEnd, length)
        for (i, span) in spans.enumerated() {
            XCTAssertGreaterThanOrEqual(span.origin, 0)
            XCTAssertLessThanOrEqual(span.origin + Upscale.tile, length)
            // What's kept lies inside the tile.
            XCTAssertGreaterThanOrEqual(span.keepStart, span.origin)
            XCTAssertLessThanOrEqual(span.keepEnd, span.origin + Upscale.tile)
            XCTAssertLessThan(span.keepStart, span.keepEnd)
            if i > 0 {
                XCTAssertEqual(span.keepStart, spans[i - 1].keepEnd)
                // A seam is never at a tile's own edge: at least the overlap inside it.
                XCTAssertGreaterThanOrEqual(span.keepStart - span.origin, Upscale.overlap)
            }
            if i < spans.count - 1 {
                XCTAssertGreaterThanOrEqual(span.origin + Upscale.tile - span.keepEnd, Upscale.overlap)
            }
        }
    }

    func testSpansCoverEveryPhotoSize() {
        for length in [256, 300, 512, 832, 1024, 1216] { check(length) }
    }

    func testTooSmallHasNoTiles() {
        XCTAssertTrue(Upscale.spans(length: 200).isEmpty)
    }

    func testTileCounts() {
        XCTAssertEqual(Upscale.spans(length: 256).count, 1)
        XCTAssertEqual(Upscale.tileCount(width: 1024, height: 1024), 25)
        XCTAssertEqual(Upscale.tileCount(width: 832, height: 1216), 4 * 6)
    }

    func testManifestProblems() {
        let file = PrivateModelManifest.File(asset: "a", path: "Upscaler.mlpackage/Manifest.json", size: 1, sha256: "x")
        XCTAssertTrue(Upscale.Manifest(format: 1, name: "n", tile: 256, scale: 4, files: [file]).problems.isEmpty)
        XCTAssertFalse(Upscale.Manifest(format: 1, name: "n", tile: 512, scale: 4, files: [file]).problems.isEmpty)
        let bad = PrivateModelManifest.File(asset: "b", path: "../x", size: 1, sha256: "x")
        XCTAssertFalse(Upscale.Manifest(format: 1, name: "n", tile: 256, scale: 4, files: [bad]).problems.isEmpty)
        XCTAssertFalse(Upscale.Manifest(format: 1, name: "n", tile: 256, scale: 4, files: []).problems.isEmpty)
    }

    func testSharpeningNeverBlamesThePhotoModel() {
        XCTAssertFalse(PictureStall.blamesModel(.sharpening(tile: 3, of: 24)))
        XCTAssertFalse(PictureProgress.isAfterLastStep(.sharpening(tile: 3, of: 24)))
        XCTAssertTrue(PictureProgress.text(.sharpening(tile: 3, of: 24), elapsed: 1, firstLoad: false).hasPrefix("Sharpening the photo"))
    }
}

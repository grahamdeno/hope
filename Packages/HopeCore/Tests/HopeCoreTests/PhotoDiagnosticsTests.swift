import XCTest
@testable import HopeCore

/// The photo diagnostics report and the batch test's rules.
final class PhotoDiagnosticsTests: XCTestCase {
    private func entry() -> PhotoDebugEntry {
        var e = PhotoDebugEntry(model: "MODEL_A", framing: "waist up", request: "REQUEST_A", prompt: "PROMPT_A",
                                negative: "NEGATIVE_A", start: "text to image, portrait 832 x 1216", steps: 28, size: 1024)
        e.seed = 42
        e.guidance = 6
        e.sampler = "DPM++ 2M Karras"
        e.faceDetail = true
        e.handDetail = false
        e.readySeconds = 312
        e.adultCheck = PhotoDiagnostics.passed
        return e
    }

    func testOldEntriesStillDecode() throws {
        let old = """
        [{"id":"\(UUID().uuidString)","date":0,"model":"M","framing":"F","request":"","prompt":"P","negative":"N","start":"S","steps":20,"size":1024}]
        """
        let decoded = try JSONDecoder().decode([PhotoDebugEntry].self, from: Data(old.utf8))
        XCTAssertEqual(decoded.count, 1)
        XCTAssertNil(decoded[0].seed)
        XCTAssertFalse(decoded[0].adultCheckPassed)
    }

    func testTextHasEveryKeyField() {
        let text = PhotoDiagnostics.text(entry(), number: 1, imageFile: "photo-01.jpg")
        for needle in ["Model: MODEL_A", "Steps: 28", "Guidance: 6.0", "Seed: 42", "Prompt: PROMPT_A", "Negative: NEGATIVE_A",
                       "Face detail: on", "Hand detail: off", "Ready after: 312 s", "Adult check: passed", "Image: photo-01.jpg",
                       "portrait 832 x 1216"] {
            XCTAssertTrue(text.contains(needle), needle)
        }
    }

    func testOnlyPassedChecksCount() {
        var e = entry()
        XCTAssertTrue(e.adultCheckPassed)
        e.adultCheck = "not kept: no answer"
        XCTAssertFalse(e.adultCheckPassed)
        e.adultCheck = nil
        XCTAssertFalse(e.adultCheckPassed)
    }

    func testBatchPromptsAreCleanedAndCapped() {
        XCTAssertEqual(PhotoBatch.defaultPrompts.count, PhotoBatch.maxPrompts)
        XCTAssertEqual(PhotoBatch.defaultPrompts.first, PhotoBatch.defaultPrompts.last)
        XCTAssertEqual(PhotoBatch.cleaned(["  a ", "", "b", "c", "d", "e", "f"]), ["a", "b", "c", "d", "e"])
    }

    func testBatchHeatRule() {
        XCTAssertEqual(PhotoBatch.heatStep(.nominal, waited: 0), .go)
        XCTAssertEqual(PhotoBatch.heatStep(.fair, waited: 0), .go)
        XCTAssertEqual(PhotoBatch.heatStep(.serious, waited: 60), .wait)
        XCTAssertEqual(PhotoBatch.heatStep(.critical, waited: 60), .wait)
        XCTAssertEqual(PhotoBatch.heatStep(.serious, waited: PhotoBatch.maxHeatWait), .stop)
    }

    func testBatchImageNames() {
        var e = entry()
        XCTAssertEqual(PhotoDiagnostics.imageName(e, number: 3), "photo-03.jpg")
        e.batchIndex = 2
        XCTAssertEqual(PhotoDiagnostics.imageName(e, number: 3), "batch-2.jpg")
    }
}

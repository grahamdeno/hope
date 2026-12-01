import XCTest
@testable import HopeCore

final class CaptionLayoutTests: XCTestCase {
    private func inside(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minX >= b.minX - 0.001 && a.minY >= b.minY - 0.001 && a.maxX <= b.maxX + 0.001 && a.maxY <= b.maxY + 0.001
    }

    func testComicWordsNeverCoverThePanelArt() {
        let panels = [CGRect(x: 0, y: 0, width: 400, height: 300), CGRect(x: 10, y: 320, width: 180, height: 90),
                      CGRect(x: 200, y: 320, width: 190, height: 40)]
        for rect in panels {
            for (c, d) in [(0.0, 0.0), (20, 0), (0, 30), (25, 40), (200, 300), (1000, 5)] {
                let slots = CaptionLayout.panel(in: rect, captionHeight: c, dialogueHeight: d)
                XCTAssertGreaterThan(slots.art.height, 0)
                XCTAssertGreaterThanOrEqual(slots.art.height, rect.height * (1 - CaptionLayout.maxTextShare) - 0.001)
                for band in [slots.caption, slots.dialogue].compactMap({ $0 }) {
                    XCTAssertFalse(CaptionLayout.overlaps(band, slots.art), "\(band) covers \(slots.art)")
                    XCTAssertTrue(inside(band, rect), "\(band) outside \(rect)")
                }
                if let a = slots.caption, let b = slots.dialogue { XCTAssertFalse(CaptionLayout.overlaps(a, b)) }
                XCTAssertLessThanOrEqual(slots.textScale, 1)
            }
        }
    }

    func testOffPhotoCaptionNeverCoversThePhoto() {
        for size in [CGSize(width: 1024, height: 1024), CGSize(width: 768, height: 1344), CGSize(width: 1344, height: 768)] {
            for placement in [CaptionLayout.Placement.above, .below] {
                for text in [10.0, 120, 600] {
                    let frame = CaptionLayout.photo(imageSize: size, textHeight: text, placement: placement)
                    XCTAssertEqual(frame.image.size, size, "the photo is never scaled or cropped")
                    XCTAssertFalse(CaptionLayout.overlaps(frame.caption, frame.image))
                    XCTAssertFalse(CaptionLayout.overlaps(frame.band!, frame.image))
                    XCTAssertTrue(inside(frame.caption, frame.band!))
                    XCTAssertTrue(inside(frame.image, CGRect(origin: .zero, size: frame.canvas)))
                    XCTAssertEqual(frame.canvas.height, size.height + frame.band!.height, accuracy: 0.001)
                    if placement == .above { XCTAssertLessThan(frame.caption.maxY, frame.image.minY + 0.001) }
                    else { XCTAssertGreaterThan(frame.caption.minY, frame.image.maxY - 0.001) }
                }
            }
        }
    }

    func testOnPhotoKeepsTheOldLayout() {
        let frame = CaptionLayout.photo(imageSize: CGSize(width: 1000, height: 1000), textHeight: 100, placement: .onPhoto, position: .bottom)
        XCTAssertEqual(frame.canvas, CGSize(width: 1000, height: 1000))
        XCTAssertNil(frame.band)
        XCTAssertEqual(frame.caption, CGRect(x: 50, y: 850, width: 900, height: 100))
    }
}

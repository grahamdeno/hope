import XCTest
@testable import HopeCore

final class AudioPrepPlanTests: XCTestCase {
    func testInProgressFirstThenNewest() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let t = Date(timeIntervalSince1970: 1_000_000)
        let items = [
            AudioPrepPlan.Item(id: a, createdAt: t, readParagraph: 0, lastOpenedAt: nil),
            AudioPrepPlan.Item(id: b, createdAt: t.addingTimeInterval(100), readParagraph: 0, lastOpenedAt: nil),
            AudioPrepPlan.Item(id: c, createdAt: t, readParagraph: 4, lastOpenedAt: t.addingTimeInterval(10)),
            AudioPrepPlan.Item(id: d, createdAt: t, readParagraph: 9, lastOpenedAt: t.addingTimeInterval(50)),
        ]
        XCTAssertEqual(AudioPrepPlan.order(items), [d, c, b, a])
    }

    func testEstimatedBytesAboutEighteenMegabytesAnHour() {
        // 15 characters a second: 54,000 characters is about an hour.
        let line = ReadingScript.Line(text: String(repeating: "a", count: 54_000), block: 0)
        let bytes = AudioPrepPlan.estimatedBytes([line])
        XCTAssertGreaterThan(bytes, 15_000_000)
        XCTAssertLessThan(bytes, 22_000_000)
        XCTAssertEqual(AudioPrepPlan.capLabel(1_000_000_000), "1 GB")
        XCTAssertEqual(AudioPrepPlan.capLabel(500_000_000), "500 MB")
    }
}

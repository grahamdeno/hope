import XCTest
@testable import HopeCore

final class ComicEstimateTests: XCTestCase {
    func testEstimateCountsPanelsAndCover() {
        XCTAssertEqual(Comics.estimateMinutes(pages: 1), 8)
        XCTAssertEqual(Comics.estimateMinutes(pages: 8), 50)
        XCTAssertEqual(Comics.estimateMinutes(pages: 0), 8)
    }
}

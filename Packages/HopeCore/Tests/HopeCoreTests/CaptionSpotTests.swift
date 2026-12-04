import XCTest
@testable import HopeCore

final class CaptionSpotTests: XCTestCase {
    func testRoundTripsPlacementAndPosition() {
        for spot in CaptionSpot.allCases {
            let back = CaptionSpot(placement: spot.placement, position: spot.position ?? .bottom)
            XCTAssertEqual(back, spot)
        }
        XCTAssertEqual(CaptionSpot(placement: .above, position: .middle), .above)
        XCTAssertNil(CaptionSpot.below.position)
    }

    func testDragMapsEdgesToBandsAndMiddleToThirds() {
        XCTAssertEqual(CaptionSpot.forDrag(fraction: -0.2), .above)
        XCTAssertEqual(CaptionSpot.forDrag(fraction: 0.05), .above)
        XCTAssertEqual(CaptionSpot.forDrag(fraction: 0.2), .top)
        XCTAssertEqual(CaptionSpot.forDrag(fraction: 0.5), .middle)
        XCTAssertEqual(CaptionSpot.forDrag(fraction: 0.8), .bottom)
        XCTAssertEqual(CaptionSpot.forDrag(fraction: 1.3), .below)
    }
}

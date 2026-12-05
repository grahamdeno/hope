import XCTest
@testable import HopeCore

/// Pinch, pan and double-tap for a full-screen video or GIF. The picture stays on screen.
final class VideoZoomTests: XCTestCase {
    let screen = VideoZoom.Size(width: 200, height: 400)

    func testScaleStaysBetweenOneAndFour() {
        XCTAssertEqual(VideoZoom.clampedScale(1), 1)
        XCTAssertEqual(VideoZoom.clampedScale(0.2), 1)
        XCTAssertEqual(VideoZoom.clampedScale(4), 4)
        XCTAssertEqual(VideoZoom.clampedScale(9), 4)
        XCTAssertEqual(VideoZoom.clampedScale(.nan), 1)
        XCTAssertEqual(VideoZoom.clampedScale(.infinity), 1)
        XCTAssertEqual(VideoZoom.minimum, 1)
        XCTAssertEqual(VideoZoom.maximum, 4)
        XCTAssertEqual(VideoZoom.doubleTapScale, 2)
    }

    func testUnzoomedPictureCannotBePanned() {
        let moved = VideoZoom.pan(startOffset: .zero, translation: VideoZoom.Point(x: 40, y: -30), scale: 1, viewport: screen)
        XCTAssertEqual(moved, .zero)
        XCTAssertEqual(VideoZoom.panLimit(scale: 1, viewport: screen), .zero)
        XCTAssertEqual(VideoZoom.panLimit(scale: 1.01, viewport: screen), .zero)
        XCTAssertFalse(VideoZoom.Transform.identity.isZoomed)
    }

    func testPanIsClampedToTheOverflow() {
        // At 2x a 200-wide picture can move 100 points either way.
        let limit = VideoZoom.panLimit(scale: 2, viewport: screen)
        XCTAssertEqual(limit.x, 100, accuracy: 0.001)
        XCTAssertEqual(limit.y, 200, accuracy: 0.001)
        let far = VideoZoom.pan(startOffset: .zero, translation: VideoZoom.Point(x: 500, y: -900), scale: 2, viewport: screen)
        XCTAssertEqual(far.x, 100, accuracy: 0.001)
        XCTAssertEqual(far.y, -200, accuracy: 0.001)
        let near = VideoZoom.pan(startOffset: VideoZoom.Point(x: 10, y: 10), translation: VideoZoom.Point(x: 5, y: -4), scale: 2, viewport: screen)
        XCTAssertEqual(near.x, 15, accuracy: 0.001)
        XCTAssertEqual(near.y, 6, accuracy: 0.001)
        XCTAssertEqual(VideoZoom.pan(startOffset: VideoZoom.Point(x: .nan, y: 0), translation: .zero, scale: 2, viewport: screen), .zero)
    }

    func testPinchStaysUnderTheFingers() {
        let finger = VideoZoom.Point(x: 160, y: 80)
        let zoomed = VideoZoom.pinch(start: .identity, magnification: 2, startCentroid: finger, centroid: finger, viewport: screen)
        XCTAssertEqual(zoomed.scale, 2, accuracy: 0.001)
        // The spot under the fingers at the start is still under them.
        let drawn = VideoZoom.viewPoint(of: finger, transform: zoomed, viewport: screen)
        XCTAssertEqual(drawn.x, finger.x, accuracy: 0.001)
        XCTAssertEqual(drawn.y, finger.y, accuracy: 0.001)
    }

    func testPinchFollowsAMovingCentroidAndClampsTheScale() {
        let start = VideoZoom.Point(x: 100, y: 200)
        let moved = VideoZoom.Point(x: 130, y: 180)
        let zoomed = VideoZoom.pinch(start: .identity, magnification: 2, startCentroid: start, centroid: moved, viewport: screen)
        let drawn = VideoZoom.viewPoint(of: start, transform: zoomed, viewport: screen)
        XCTAssertEqual(drawn.x, moved.x, accuracy: 0.001)
        XCTAssertEqual(drawn.y, moved.y, accuracy: 0.001)
        let capped = VideoZoom.pinch(start: .identity, magnification: 20, startCentroid: start, centroid: start, viewport: screen)
        XCTAssertEqual(capped.scale, 4, accuracy: 0.001)
        let shrunk = VideoZoom.pinch(start: VideoZoom.Transform(scale: 3, offset: .zero), magnification: 0.1,
                                     startCentroid: start, centroid: start, viewport: screen)
        XCTAssertEqual(shrunk, .identity)
        XCTAssertEqual(VideoZoom.pinch(start: .identity, magnification: .nan, startCentroid: start, centroid: start, viewport: screen), .identity)
    }

    func testDoubleTapTogglesBetweenFittedAndTwoTimesAtThePoint() {
        let corner = VideoZoom.Point(x: 10, y: 20)
        let zoomed = VideoZoom.toggled(current: .identity, at: corner, viewport: screen)
        XCTAssertEqual(zoomed.scale, 2, accuracy: 0.001)
        let drawn = VideoZoom.viewPoint(of: corner, transform: zoomed, viewport: screen)
        XCTAssertEqual(drawn.x, corner.x, accuracy: 0.001)
        XCTAssertEqual(drawn.y, corner.y, accuracy: 0.001)
        XCTAssertTrue(zoomed.isZoomed)
        XCTAssertEqual(VideoZoom.toggled(current: zoomed, at: corner, viewport: screen), .identity)
        // The center needs no pan.
        let center = VideoZoom.toggled(current: .identity, at: VideoZoom.Point(x: 100, y: 200), viewport: screen)
        XCTAssertEqual(center.offset, .zero)
        XCTAssertEqual(center.scale, 2, accuracy: 0.001)
    }

    func testACornerDoubleTapDoesNotSlideThePictureOff() {
        let edge = VideoZoom.Point(x: 0, y: 0)
        let zoomed = VideoZoom.toggled(current: .identity, at: edge, viewport: screen)
        let limit = VideoZoom.panLimit(scale: zoomed.scale, viewport: screen)
        XCTAssertLessThanOrEqual(abs(zoomed.offset.x), limit.x + 0.001)
        XCTAssertLessThanOrEqual(abs(zoomed.offset.y), limit.y + 0.001)
    }

    func testThumbZoomIsProportionalAndVertical() {
        XCTAssertFalse(VideoZoom.thumbZoomStarts(dx: 0, dy: 10))
        XCTAssertTrue(VideoZoom.thumbZoomStarts(dx: 5, dy: -30))
        XCTAssertFalse(VideoZoom.thumbZoomStarts(dx: 40, dy: 30))
        XCTAssertEqual(VideoZoom.thumbMagnification(dy: 0), 1, accuracy: 1e-9)
        XCTAssertGreaterThan(VideoZoom.thumbMagnification(dy: -200), VideoZoom.thumbMagnification(dy: -100))
        XCTAssertGreaterThan(VideoZoom.thumbMagnification(dy: -100), 1)
        XCTAssertLessThan(VideoZoom.thumbMagnification(dy: 100), 1)
    }
}

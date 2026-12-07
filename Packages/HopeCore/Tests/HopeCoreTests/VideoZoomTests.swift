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

    func testSlideZoomFollowsTheFingerSmoothly() {
        XCTAssertTrue(VideoZoom.slideZoomStarts(dx: 12, dy: 4))
        XCTAssertFalse(VideoZoom.slideZoomStarts(dx: 4, dy: 12))
        XCTAssertFalse(VideoZoom.slideZoomStarts(dx: .nan, dy: 0))
        let center = VideoZoom.Point(x: 100, y: 200)
        var slide = VideoZoom.Slide(base: .identity, anchor: center, position: 0)
        // The scale climbs with every tiny step (only the first 1% shows as fitted): no steps or snaps.
        var previous = 1.0
        for x in stride(from: 1.0, through: 120, by: 1) {
            let t = slide.move(to: x, viewport: screen)
            XCTAssertGreaterThanOrEqual(t.scale, previous)
            XCTAssertLessThan(t.scale - previous, 0.02)
            previous = t.scale
        }
        XCTAssertEqual(previous, exp(120 / VideoZoom.slidePointsPerE), accuracy: 1e-6)
        // Back to the start returns to 1x.
        XCTAssertEqual(slide.move(to: 0, viewport: screen), .identity)
        // Left of the start stays at 1x.
        XCTAssertEqual(slide.move(to: -80, viewport: screen), .identity)
    }

    func testSlideZoomTurnsBackAtOnceAtTheLimits() {
        var slide = VideoZoom.Slide(base: .identity, anchor: VideoZoom.Point(x: 100, y: 200), position: 0)
        XCTAssertEqual(slide.move(to: 2000, viewport: screen).scale, VideoZoom.maximum, accuracy: 1e-9)
        // Far past the limit, the first move back already zooms out.
        XCTAssertLessThan(slide.move(to: 1990, viewport: screen).scale, VideoZoom.maximum)
        XCTAssertEqual(slide.move(to: -5000, viewport: screen), .identity)
        XCTAssertGreaterThan(slide.move(to: -4990, viewport: screen).scale, 1)
    }

    func testSlideZoomKeepsTheTouchedSpotStill() {
        let touched = VideoZoom.Point(x: 150, y: 100)
        var slide = VideoZoom.Slide(base: .identity, anchor: touched, position: 0)
        let t = slide.move(to: 90, viewport: screen)
        let drawn = VideoZoom.viewPoint(of: touched, transform: t, viewport: screen)
        XCTAssertEqual(drawn.x, touched.x, accuracy: 0.001)
        XCTAssertEqual(drawn.y, touched.y, accuracy: 0.001)
        // Starting from a zoomed picture carries on from its scale.
        let zoomed = VideoZoom.Transform(scale: 2, offset: .zero)
        var more = VideoZoom.Slide(base: zoomed, anchor: VideoZoom.Point(x: 100, y: 200), position: 50)
        XCTAssertEqual(more.move(to: 50, viewport: screen), zoomed)
        XCTAssertLessThan(more.move(to: 0, viewport: screen).scale, 2)
    }
}

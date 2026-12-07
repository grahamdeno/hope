import Foundation

/// Pinch, pan and double-tap zoom for a full-screen video or GIF. The picture is scaled around the
/// center of the screen, then shifted by `offset`. One times is the fitted picture. The offset is
/// clamped so the picture cannot be dragged entirely off the screen.
public enum VideoZoom {
    public static let minimum: Double = 1
    public static let maximum: Double = 4
    /// Double-tap zoom. A second double-tap returns to `minimum`.
    public static let doubleTapScale: Double = 2
    /// At or below this, a one-finger drag seeks or dismisses. Above it, that drag pans.
    public static let zoomedThreshold: Double = 1.01

    public struct Size: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public init(width: Double, height: Double) {
            self.width = width
            self.height = height
        }
    }

    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
        public static let zero = Point(x: 0, y: 0)
    }

    public struct Transform: Equatable, Sendable {
        public var scale: Double
        public var offset: Point
        public init(scale: Double, offset: Point) {
            self.scale = scale
            self.offset = offset
        }
        public static let identity = Transform(scale: minimum, offset: .zero)
        public var isZoomed: Bool { Self.isZoomed(scale) }
        public static func isZoomed(_ scale: Double) -> Bool {
            scale.isFinite && scale > zoomedThreshold
        }
    }

    public static func clampedScale(_ scale: Double) -> Double {
        guard scale.isFinite else { return minimum }
        return min(maximum, max(minimum, scale))
    }

    /// How far the picture may move at this scale. Zero when it isn't zoomed or the screen size is unusable.
    public static func panLimit(scale: Double, viewport: Size) -> Point {
        let scale = clampedScale(scale)
        guard Transform.isZoomed(scale), viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 0, viewport.height > 0 else { return .zero }
        return Point(x: viewport.width * (scale - 1) / 2, y: viewport.height * (scale - 1) / 2)
    }

    public static func clampedOffset(_ offset: Point, scale: Double, viewport: Size) -> Point {
        guard offset.x.isFinite, offset.y.isFinite else { return .zero }
        let limit = panLimit(scale: scale, viewport: viewport)
        return Point(x: min(limit.x, max(-limit.x, offset.x)), y: min(limit.y, max(-limit.y, offset.y)))
    }

    /// `magnification` is the pinch distance now divided by the distance when the pinch began.
    /// The content under `startCentroid` follows `centroid`, so the zoom stays under the fingers.
    /// Thumb zoom: after a press and hold, a move this far up or down (and mostly vertical) zooms.
    public static let thumbZoomDistance: Double = 20

    public static func thumbZoomStarts(dx: Double, dy: Double) -> Bool {
        guard dx.isFinite, dy.isFinite else { return false }
        return abs(dy) > thumbZoomDistance && abs(dy) > 2 * abs(dx)
    }

    /// Up (negative dy) zooms in, down zooms out: 180 points up is about 2.7x the starting scale.
    public static func thumbMagnification(dy: Double) -> Double {
        guard dy.isFinite else { return 1 }
        return exp(-dy / 180)
    }

    /// Slide zoom (his request): a one-finger slide sideways zooms, right in and left out, tied
    /// straight to the finger with no steps. This many points of travel multiply the scale by e
    /// (about 2.7x), so a thumb's sweep across the screen goes from 1x to the 4x limit.
    public static let slidePointsPerE: Double = 150

    /// A one-finger slide that is mostly sideways starts slide zoom.
    public static func slideZoomStarts(dx: Double, dy: Double) -> Bool {
        guard dx.isFinite, dy.isFinite else { return false }
        return abs(dx) > abs(dy)
    }

    /// One slide-zoom gesture. The scale follows the finger continuously and is kept between 1x and
    /// 4x step by step, so turning back at a limit responds at once (no dead travel). The zoom stays
    /// on the spot where the finger first touched.
    public struct Slide: Equatable, Sendable {
        public private(set) var base: Transform
        public private(set) var anchor: Point
        public private(set) var scale: Double
        private var last: Double
        private let pointsPerE: Double

        /// `position` is the finger's coordinate along the slide axis, growing in the zoom-in direction.
        public init(base: Transform, anchor: Point, position: Double, pointsPerE: Double = VideoZoom.slidePointsPerE) {
            let base = base.scale.isFinite && base.scale > 0 ? base : .identity
            self.base = base
            self.anchor = anchor
            self.scale = VideoZoom.clampedScale(base.scale)
            self.last = position.isFinite ? position : 0
            self.pointsPerE = pointsPerE > 0 ? pointsPerE : VideoZoom.slidePointsPerE
        }

        /// Moves the finger to `position` and returns the picture's transform.
        public mutating func move(to position: Double, viewport: Size) -> Transform {
            if position.isFinite {
                scale = VideoZoom.clampedScale(scale * exp((position - last) / pointsPerE))
                last = position
            }
            return VideoZoom.pinch(start: base, magnification: scale / base.scale, startCentroid: anchor,
                                   centroid: anchor, viewport: viewport)
        }
    }

    public static func pinch(start: Transform, magnification: Double, startCentroid: Point, centroid: Point,
                             viewport: Size) -> Transform {
        guard start.scale.isFinite, start.scale > 0, magnification.isFinite, magnification > 0,
              startCentroid.x.isFinite, startCentroid.y.isFinite, centroid.x.isFinite, centroid.y.isFinite,
              start.offset.x.isFinite, start.offset.y.isFinite else {
            return fitted(start, in: viewport)
        }
        let scale = clampedScale(start.scale * magnification)
        let center = Point(x: viewport.width / 2, y: viewport.height / 2)
        let ratio = scale / start.scale
        let offset = Point(
            x: centroid.x - center.x - (startCentroid.x - start.offset.x - center.x) * ratio,
            y: centroid.y - center.y - (startCentroid.y - start.offset.y - center.y) * ratio
        )
        return fitted(Transform(scale: scale, offset: clampedOffset(offset, scale: scale, viewport: viewport)), in: viewport)
    }

    public static func pan(startOffset: Point, translation: Point, scale: Double, viewport: Size) -> Point {
        guard startOffset.x.isFinite, startOffset.y.isFinite, translation.x.isFinite, translation.y.isFinite else {
            return clampedOffset(startOffset, scale: scale, viewport: viewport)
        }
        return clampedOffset(
            Point(x: startOffset.x + translation.x, y: startOffset.y + translation.y),
            scale: scale, viewport: viewport
        )
    }

    /// Zoomed goes back to fitted. Fitted goes to `doubleTapScale`, keeping `point` under the finger.
    public static func toggled(current: Transform, at point: Point, viewport: Size) -> Transform {
        if current.isZoomed { return .identity }
        return pinch(start: .identity, magnification: doubleTapScale, startCentroid: point, centroid: point, viewport: viewport)
    }

    /// Where a content point that sat at `content` when fitted (scale 1, no offset) is drawn now.
    public static func viewPoint(of content: Point, transform: Transform, viewport: Size) -> Point {
        let center = Point(x: viewport.width / 2, y: viewport.height / 2)
        return Point(
            x: center.x + (content.x - center.x) * transform.scale + transform.offset.x,
            y: center.y + (content.y - center.y) * transform.scale + transform.offset.y
        )
    }

    /// A scale that isn't zoomed has no offset. A bad scale becomes fitted.
    static func fitted(_ transform: Transform, in viewport: Size) -> Transform {
        let scale = clampedScale(transform.scale)
        guard Transform.isZoomed(scale) else { return .identity }
        return Transform(scale: scale, offset: clampedOffset(transform.offset, scale: scale, viewport: viewport))
    }
}

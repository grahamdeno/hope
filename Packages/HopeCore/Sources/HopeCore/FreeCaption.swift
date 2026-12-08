import Foundation

/// Words placed freely on a video or GIF, like a story editor (his request): dragged anywhere and
/// pinched bigger or smaller. Kept as fractions of the frame so the preview (a small still) and the
/// full-size video agree. Pure geometry, so it's tested on Linux.
public struct FreeCaption: Equatable, Codable, Sendable {
    /// The middle of the words, as a share of the frame's width and height (0...1).
    public var centerX: Double
    public var centerY: Double
    /// Size against the normal caption size for these words.
    public var scale: Double

    public static let scaleRange: ClosedRange<Double> = 0.4...3.0
    /// Where new words start: centered, in the lower part of the frame.
    public static let start = FreeCaption(centerX: 0.5, centerY: 0.78, scale: 1)

    public init(centerX: Double, centerY: Double, scale: Double) {
        self.centerX = centerX
        self.centerY = centerY
        self.scale = scale
    }

    /// Kept on the frame with a sensible size.
    public var clamped: FreeCaption {
        FreeCaption(centerX: min(max(centerX, 0), 1), centerY: min(max(centerY, 0), 1),
                    scale: min(max(scale, Self.scaleRange.lowerBound), Self.scaleRange.upperBound))
    }

    /// Moved by a drag of `dx`, `dy` points on a frame shown `width` by `height` points.
    public func moved(dx: Double, dy: Double, width: Double, height: Double) -> FreeCaption {
        guard width > 0, height > 0 else { return self }
        return FreeCaption(centerX: centerX + dx / width, centerY: centerY + dy / height, scale: scale).clamped
    }

    /// Pinched by `factor`.
    public func scaled(by factor: Double) -> FreeCaption {
        FreeCaption(centerX: centerX, centerY: centerY, scale: scale * factor).clamped
    }

    /// The font size for these words on a frame `width` wide.
    public func fontSize(width: Double, text: String) -> Double {
        CaptionOverlay.startingFontSize(width: width, text: text) * clamped.scale
    }

    /// Where a block of words `textSize` big goes on a `canvas`: centered on the point, but never
    /// past an edge (the words always stay whole on the frame).
    public func rect(canvas: CGSize, textSize: CGSize) -> CGRect {
        let w = min(Double(textSize.width), Double(canvas.width))
        let h = min(Double(textSize.height), Double(canvas.height))
        let c = clamped
        let x = min(max(c.centerX * Double(canvas.width) - w / 2, 0), Double(canvas.width) - w)
        let y = min(max(c.centerY * Double(canvas.height) - h / 2, 0), Double(canvas.height) - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

import Foundation

/// Where words go so they never cover a picture (his rules, t133u and t134u). Comic narration and
/// dialogue always sit in bands outside the panel art; a captioned photo can keep its caption on the
/// photo or put it in a solid band above or below. Pure geometry, so it's tested on Linux.
public enum CaptionLayout {
    public enum Placement: String, Codable, Sendable, CaseIterable {
        case onPhoto, above, below
        public var label: String {
            switch self {
            case .onPhoto: "On photo"
            case .above: "Above photo"
            case .below: "Below photo"
            }
        }
        public var isOffPhoto: Bool { self != .onPhoto }
    }

    /// The band's color for off-photo captions: picked from the picture, or plain black or white.
    public enum Band: String, Codable, Sendable, CaseIterable {
        case auto, black, white
        public var label: String {
            switch self {
            case .auto: "From photo"
            case .black: "Black"
            case .white: "White"
            }
        }
    }

    public struct Frame: Equatable, Sendable {
        /// The whole finished picture (taller than the photo when the caption is off it).
        public var canvas: CGSize
        /// Where the photo is drawn, at its full size, never cropped or scaled.
        public var image: CGRect
        /// Where the words are drawn.
        public var caption: CGRect
        /// The solid band behind the words (off-photo only).
        public var band: CGRect?
    }

    /// The share of the photo's width kept as a margin around the words.
    public static let margin = 0.05

    /// A captioned photo. `textHeight` is the words' height when wrapped to `textWidth(imageWidth:)`.
    public static func photo(imageSize: CGSize, textHeight: Double, placement: Placement,
                             position: CaptionOverlay.Position = .bottom) -> Frame {
        let w = Double(imageSize.width), h = Double(imageSize.height)
        let m = w * margin
        let textHeight = max(0, textHeight)
        switch placement {
        case .onPhoto:
            let y: Double = switch position {
            case .top: m
            case .middle: (h - textHeight) / 2
            case .bottom: h - m - textHeight
            }
            return Frame(canvas: imageSize, image: CGRect(x: 0, y: 0, width: w, height: h),
                         caption: CGRect(x: m, y: y, width: w - m * 2, height: textHeight), band: nil)
        case .above, .below:
            let pad = w * 0.04
            let bandHeight = (textHeight + pad * 2).rounded(.up)
            let bandY = placement == .above ? 0 : h
            let imageY = placement == .above ? bandHeight : 0
            let band = CGRect(x: 0, y: bandY, width: w, height: bandHeight)
            return Frame(canvas: CGSize(width: w, height: h + bandHeight),
                         image: CGRect(x: 0, y: imageY, width: w, height: h),
                         caption: CGRect(x: m, y: bandY + pad, width: w - m * 2, height: textHeight), band: band)
        }
    }

    public static func textWidth(imageWidth: Double) -> Double { imageWidth * (1 - margin * 2) }

    /// One comic panel: narration in a band on top, dialogue in a band underneath, the art in
    /// between. Bands are sized to their text; if the words would take more than `maxTextShare` of
    /// the panel, the bands are capped there and the words are shrunk to fit (`textScale`).
    public struct PanelSlots: Equatable, Sendable {
        public var art: CGRect
        public var caption: CGRect?
        public var dialogue: CGRect?
        /// 1 when the words fit at their size; below 1, draw them this much smaller.
        public var textScale: Double
    }

    public static let maxTextShare = 0.5

    public static func panel(in rect: CGRect, captionHeight: Double, dialogueHeight: Double) -> PanelSlots {
        let h = Double(rect.height)
        var c = max(0, captionHeight), d = max(0, dialogueHeight)
        let limit = h * maxTextShare
        var scale = 1.0
        if c + d > limit, c + d > 0 {
            scale = limit / (c + d)
            c *= scale
            d *= scale
        }
        let x = Double(rect.minX), y = Double(rect.minY), w = Double(rect.width)
        let caption = c > 0 ? CGRect(x: x, y: y, width: w, height: c) : nil
        let dialogue = d > 0 ? CGRect(x: x, y: y + h - d, width: w, height: d) : nil
        let art = CGRect(x: x, y: y + c, width: w, height: h - c - d)
        return PanelSlots(art: art, caption: caption, dialogue: dialogue, textScale: scale)
    }

    /// True when two rectangles share any area (touching edges don't count).
    public static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let w = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let h = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        return w > 0.0001 && h > 0.0001
    }
}

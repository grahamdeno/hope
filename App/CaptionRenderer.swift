import UIKit
import HopeCore

/// Draws a caption onto a finished picture: centred, wrapped, sized to fit, at the top, middle or
/// bottom, in one of three styles. Stable Diffusion is never asked to draw text.
enum CaptionRenderer {
    static func bake(_ image: UIImage, text: String, position: CaptionOverlay.Position,
                     style: CaptionOverlay.Style = .outline, placement: CaptionLayout.Placement = .onPhoto,
                     band: CaptionLayout.Band = .auto, fixedColor: UIColor? = nil,
                     transparent: Bool = false) -> UIImage {
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // Transparent: only the words (and a band, with a clear hole where the picture goes), for
        // laying over video frames (`VideoCaptionBurn`).
        format.opaque = !transparent
        let caption = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let margin = size.width * CaptionLayout.margin
        let maxWidth = CaptionLayout.textWidth(imageWidth: size.width)
        let maxHeight = size.height * CaptionOverlay.maxHeightShare
        let floor = size.width * 0.035
        // Measured with the exact font, weight and width it is drawn with. The band used to be measured in the
        // condensed outline font but drawn in the wider heavy one, so the words wrapped onto a line the band
        // didn't have and the end of the caption was cut off.
        func drawn(_ size: CGFloat) -> NSAttributedString {
            if placement.isOffPhoto { return string(caption, fontSize: size, outline: false, weight: .heavy) }
            switch style {
            case .outline: return string(caption, fontSize: size, outline: true)
            case .bar: return string(caption, fontSize: size * 0.85, outline: false, weight: .semibold)
            case .soft: return string(caption, fontSize: size * 0.9, outline: false, weight: .medium, shadow: true)
            }
        }
        func measured(_ size: CGFloat) -> CGRect {
            let rect = measure(drawn(size), width: maxWidth)
            // A little room below the last line so no descender or shadow is clipped.
            return CGRect(x: 0, y: 0, width: rect.width, height: (rect.height + size * 0.12).rounded(.up))
        }
        var fontSize = CaptionOverlay.startingFontSize(width: size.width, text: caption)
        var box = measured(fontSize)
        while box.height > maxHeight, fontSize > floor {
            fontSize *= 0.9
            box = measured(fontSize)
        }
        guard !caption.isEmpty else {
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        }
        if placement.isOffPhoto {
            // His choice (t134u): a solid band above or below, sized to the words; the photo is drawn whole.
            let frame = CaptionLayout.photo(imageSize: size, textHeight: box.height, placement: placement)
            let color = fixedColor ?? bandColor(band, image: image)
            let textColor: UIColor = luminance(color) > 0.55 ? .black : .white
            return UIGraphicsImageRenderer(size: frame.canvas, format: format).image { _ in
                color.setFill()
                UIRectFill(CGRect(origin: .zero, size: frame.canvas))
                if transparent {
                    UIGraphicsGetCurrentContext()?.clear(frame.image)
                } else {
                    image.draw(in: frame.image)
                }
                string(caption, fontSize: fontSize, outline: false, weight: .heavy, color: textColor)
                    .draw(with: frame.caption, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            }
        }
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            if !transparent { image.draw(in: CGRect(origin: .zero, size: size)) }
            let y: CGFloat = switch position {
            case .top: margin
            case .middle: (size.height - box.height) / 2
            case .bottom: size.height - margin - box.height
            }
            let rect = CGRect(x: margin, y: y, width: maxWidth, height: box.height)
            switch style {
            case .outline:
                // Outline pass, then the fill on top, so the outline sits outside the letters.
                string(caption, fontSize: fontSize, outline: true).draw(with: rect, options: .usesLineFragmentOrigin, context: nil)
                string(caption, fontSize: fontSize, outline: false).draw(with: rect, options: .usesLineFragmentOrigin, context: nil)
            case .bar:
                let pad = fontSize * 0.35
                let band = CGRect(x: 0, y: rect.minY - pad, width: size.width, height: rect.height + pad * 2)
                UIColor.black.withAlphaComponent(0.62).setFill()
                UIRectFillUsingBlendMode(band, .normal)
                string(caption, fontSize: fontSize * 0.85, outline: false, weight: .semibold)
                    .draw(with: rect.insetBy(dx: 0, dy: fontSize * 0.07), options: .usesLineFragmentOrigin, context: nil)
            case .soft:
                string(caption, fontSize: fontSize * 0.9, outline: false, weight: .medium, shadow: true)
                    .draw(with: rect, options: .usesLineFragmentOrigin, context: nil)
            }
        }
    }

    /// One freely placed block of words (the story-style editor).
    struct FreePart {
        var text: String
        var spot: FreeCaption
    }

    /// Freely placed words (the story-style editor): each part drawn on one clear canvas `size` big,
    /// centred on its spot and sized by its scale, shrunk when needed so it never takes more than
    /// `FreeCaption.maxHeightShare` of the frame, and kept whole on the frame.
    static func free(size: CGSize, parts: [FreePart], style: CaptionOverlay.Style, split: Bool) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            for part in parts {
                drawFree(part.text, spot: part.spot, style: style, canvas: size,
                         maxHeight: size.height * CGFloat(FreeCaption.maxHeightShare(split: split)))
            }
        }
    }

    private static func drawFree(_ text: String, spot: FreeCaption, style: CaptionOverlay.Style, canvas size: CGSize,
                                 maxHeight: CGFloat) {
        let caption = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !caption.isEmpty else { return }
        let maxWidth = CGFloat(CaptionLayout.textWidth(imageWidth: Double(size.width)))
        func drawn(_ fontSize: CGFloat) -> NSAttributedString {
            switch style {
            case .outline: string(caption, fontSize: fontSize, outline: false)
            case .bar: string(caption, fontSize: fontSize * 0.85, outline: false, weight: .semibold)
            case .soft: string(caption, fontSize: fontSize * 0.9, outline: false, weight: .medium, shadow: true)
            }
        }
        func height(_ fontSize: CGFloat) -> CGFloat {
            (measure(drawn(fontSize), width: maxWidth).height + fontSize * 0.12).rounded(.up)
        }
        var fontSize = CGFloat(spot.fontSize(width: Double(size.width), text: caption))
        let floor = size.width * 0.03
        var boxHeight = height(fontSize)
        while boxHeight > maxHeight, fontSize > floor {
            fontSize *= 0.92
            boxHeight = height(fontSize)
        }
        let rect = spot.rect(canvas: size, textSize: CGSize(width: maxWidth, height: boxHeight))
        switch style {
        case .outline:
            string(caption, fontSize: fontSize, outline: true).draw(with: rect, options: .usesLineFragmentOrigin, context: nil)
            drawn(fontSize).draw(with: rect, options: .usesLineFragmentOrigin, context: nil)
        case .bar:
            let pad = fontSize * 0.35
            let band = CGRect(x: 0, y: rect.minY - pad, width: size.width, height: rect.height + pad * 2)
            UIColor.black.withAlphaComponent(0.62).setFill()
            UIRectFillUsingBlendMode(band, .normal)
            drawn(fontSize).draw(with: rect.insetBy(dx: 0, dy: fontSize * 0.07), options: .usesLineFragmentOrigin, context: nil)
        case .soft:
            drawn(fontSize).draw(with: rect, options: .usesLineFragmentOrigin, context: nil)
        }
    }

    /// Black, white, or a deep version of the photo's average color (so the band suits the picture).
    static func bandColor(_ band: CaptionLayout.Band, image: UIImage) -> UIColor {
        switch band {
        case .black: return .black
        case .white: return .white
        case .auto:
            guard let cg = image.cgImage else { return .black }
            var pixel = [UInt8](repeating: 0, count: 4)
            let drawn: Bool = pixel.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                ctx.interpolationQuality = .medium
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return true
            }
            guard drawn else { return .black }
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
                .getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            return UIColor(hue: h, saturation: min(s, 0.6), brightness: min(b, 0.28), alpha: 1)
        }
    }

    private static func luminance(_ color: UIColor) -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    private static func font(_ size: CGFloat, weight: UIFont.Weight = .black) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: weight, width: weight == .black ? .condensed : .standard)
    }

    private static func string(_ text: String, fontSize: CGFloat, outline: Bool, weight: UIFont.Weight = .black,
                               shadow softShadow: Bool = false, color: UIColor = .white) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineHeightMultiple = 0.95
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(fontSize, weight: weight),
            .paragraphStyle: paragraph,
        ]
        if outline {
            attributes[.foregroundColor] = UIColor.black
            attributes[.strokeColor] = UIColor.black
            attributes[.strokeWidth] = 16.0 // positive: outline only, as a share of the font size
            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.55)
            shadow.shadowBlurRadius = fontSize * 0.12
            shadow.shadowOffset = .zero
            attributes[.shadow] = shadow
        } else {
            attributes[.foregroundColor] = color
            if softShadow {
                let shadow = NSShadow()
                shadow.shadowColor = UIColor.black.withAlphaComponent(0.8)
                shadow.shadowBlurRadius = fontSize * 0.25
                shadow.shadowOffset = CGSize(width: 0, height: fontSize * 0.04)
                attributes[.shadow] = shadow
            }
        }
        return NSAttributedString(string: text, attributes: attributes)
    }

    private static func measure(_ text: NSAttributedString, width: CGFloat) -> CGRect {
        text.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
        ).integral
    }
}

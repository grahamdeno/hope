import UIKit
import HopeCore

/// Draws a caption onto a finished picture: centred, wrapped, sized to fit, at the top, middle or
/// bottom, in one of three styles. Stable Diffusion is never asked to draw text.
enum CaptionRenderer {
    static func bake(_ image: UIImage, text: String, position: CaptionOverlay.Position,
                     style: CaptionOverlay.Style = .outline) -> UIImage {
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let caption = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
            guard !caption.isEmpty else { return }
            let margin = size.width * 0.05
            let maxWidth = size.width - margin * 2
            let maxHeight = size.height * CaptionOverlay.maxHeightShare
            let floor = size.width * 0.035
            var fontSize = CaptionOverlay.startingFontSize(width: size.width, text: caption)
            var box = measure(caption, fontSize: fontSize, width: maxWidth)
            while box.height > maxHeight, fontSize > floor {
                fontSize *= 0.9
                box = measure(caption, fontSize: fontSize, width: maxWidth)
            }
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

    private static func font(_ size: CGFloat, weight: UIFont.Weight = .black) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: weight, width: weight == .black ? .condensed : .standard)
    }

    private static func string(_ text: String, fontSize: CGFloat, outline: Bool, weight: UIFont.Weight = .black,
                               shadow softShadow: Bool = false) -> NSAttributedString {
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
            attributes[.foregroundColor] = UIColor.white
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

    private static func measure(_ text: String, fontSize: CGFloat, width: CGFloat) -> CGRect {
        string(text, fontSize: fontSize, outline: true).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
        ).integral
    }
}

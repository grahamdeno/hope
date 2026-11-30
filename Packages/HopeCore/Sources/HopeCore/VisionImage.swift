import Foundation
import CoreGraphics

/// Prepares a photo for the vision model: 8-bit sRGB RGB, no alpha, longest side at most
/// `maxSide` (Gemma 3's vision tower works at 896 x 896). HEIC, 16-bit, wide colour, alpha and huge
/// photos all come out the same way, so the vision step never sees a format it can't take.
public enum VisionImage {
    public static let gemmaSide = 896

    /// Redraws `image` into a plain 8-bit RGB bitmap, scaled down to fit `maxSide`.
    public static func normalize(_ image: CGImage, maxSide: Int = gemmaSide) -> CGImage? {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = min(1.0, Double(maxSide) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return nil }
        // Transparent areas become white rather than black.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Tightly packed RGB bytes (width x height x 3), the layout llama.cpp's mtmd_bitmap expects.
    public static func rgbBytes(_ image: CGImage) -> (bytes: [UInt8], width: Int, height: Int)? {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let rgba = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            rgb[i * 3] = rgba[i * 4]
            rgb[i * 3 + 1] = rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return (rgb, width, height)
    }
}

extension VisionPrompt {
    /// The full Gemma 3 prompt, with exactly one media marker per photo, before the instruction.
    public static func gemmaPrompt(instruction: String, marker: String, count: Int = 1) -> String {
        let markers = Array(repeating: marker, count: max(1, count)).joined(separator: "\n")
        return "<start_of_turn>user\n\(markers)\n\(instruction)<end_of_turn>\n<start_of_turn>model\n"
    }
}

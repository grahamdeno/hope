import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers
import HopeCore

/// Animated GIFs, all on the phone with ImageIO: read frames, write a GIF into Hope's protected
/// Images folder, and draw a caption on every frame. GIFs are never saved to Photos or shared.
enum GIFTools {
    struct Frames {
        var images: [CGImage]
        var delays: [Double]
        var loops: Int
    }

    static let maxFrames = 300
    static let maxSide = 720

    /// Frames of a GIF, animated WebP, animated PNG or HEIF sequence (or one frame of a still
    /// image), scaled down to `maxSide`, at most `frameLimit` frames.
    static func frames(_ data: Data, maxSide: Int = GIFTools.maxSide, frameLimit: Int = GIFTools.maxFrames) -> Frames? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = min(CGImageSourceGetCount(source), frameLimit)
        guard count > 0 else { return nil }
        var images: [CGImage] = []
        var delays: [Double] = []
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ] as CFDictionary
        for index in 0..<count {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options) else { continue }
            images.append(image)
            let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            delays.append(frameDelay(props))
        }
        let top = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let loops = ((top?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] as? Int)
            ?? ((top?[kCGImagePropertyWebPDictionary] as? [CFString: Any])?[kCGImagePropertyWebPLoopCount] as? Int)
            ?? ((top?[kCGImagePropertyPNGDictionary] as? [CFString: Any])?[kCGImagePropertyAPNGLoopCount] as? Int)
            ?? ((top?[kCGImagePropertyHEICSDictionary] as? [CFString: Any])?[kCGImagePropertyHEICSLoopCount] as? Int) ?? 0
        return images.isEmpty ? nil : Frames(images: images, delays: delays, loops: loops)
    }

    /// One frame's delay from whichever animated format it is (GIF, WebP, PNG, HEIF sequence).
    private static func frameDelay(_ props: [CFString: Any]?) -> Double {
        let pairs: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        for (dictionary, unclamped, clamped) in pairs {
            guard let d = props?[dictionary] as? [CFString: Any] else { continue }
            if let delay = (d[unclamped] as? Double) ?? (d[clamped] as? Double) { return delay < 0.02 ? 0.1 : delay }
        }
        return 0.1
    }

    /// True for an animation (WebP, PNG or HEIF sequence with frame timing), not just a file that
    /// holds several pictures (a burst or a multi-picture JPEG).
    static func isAnimation(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 1, nil) as? [CFString: Any] else { return false }
        let timed: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        return timed.contains { keys in
            guard let d = props[keys.0] as? [CFString: Any] else { return false }
            return d[keys.1] != nil || d[keys.2] != nil
        }
    }

    static func frameCount(_ data: Data) -> Int {
        CGImageSourceCreateWithData(data as CFData, nil).map(CGImageSourceGetCount) ?? 0
    }

    static func encode(_ frames: Frames) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames.images.count, nil) else { return nil }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: frames.loops],
        ] as CFDictionary)
        for (index, image) in frames.images.enumerated() {
            let delay = ImageImport.clampDelay(frames.delays[safe: index] ?? 0.1)
            CGImageDestinationAddImage(destination, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay],
            ] as CFDictionary)
        }
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// The caption drawn on every frame (same placement and style as still photos).
    static func captioned(_ data: Data, text: String, position: CaptionOverlay.Position, style: CaptionOverlay.Style,
                          placement: CaptionLayout.Placement = .onPhoto, band: CaptionLayout.Band = .auto) -> Data? {
        guard var frames = frames(data) else { return nil }
        guard !text.isEmpty else { return data }
        // Off the photo, every frame gets the first frame's band color so the band doesn't flicker.
        let fixedBand: CaptionLayout.Band = band
        let firstColor = frames.images.first.map { CaptionRenderer.bandColor(fixedBand, image: UIImage(cgImage: $0)) }
        frames.images = frames.images.map { image in
            CaptionRenderer.bake(UIImage(cgImage: image), text: text, position: position, style: style,
                                 placement: placement, band: fixedBand, fixedColor: firstColor).cgImage ?? image
        }
        return encode(frames)
    }

    /// Frames of different sizes are fitted (center crop) to the first one's size, for GIFs made from the library.
    static func fitted(_ images: [CGImage]) -> [CGImage] {
        guard let first = images.first else { return [] }
        let size = CGSize(width: first.width, height: first.height)
        return images.map { image in
            guard image.width != first.width || image.height != first.height else { return image }
            let renderer = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            let scale = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
            let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
            return renderer.image { _ in
                UIImage(cgImage: image).draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
            }.cgImage ?? image
        }
    }

    /// Writes a GIF inside the app only, with complete file protection.
    static func write(_ data: Data) throws -> String {
        let name = "studio-\(UUID().uuidString).gif"
        let url = Storage.imagesDirectory.appending(path: name)
        try Storage.writePicture(data, to: url)
        return name
    }

    /// A playable UIImage for a GIF file.
    static func animatedImage(_ data: Data) -> UIImage? {
        guard let frames = frames(data) else { return nil }
        let images = frames.images.map { UIImage(cgImage: $0) }
        if images.count == 1 { return images[0] }
        return UIImage.animatedImage(with: images, duration: frames.delays.reduce(0, +))
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Plays an animated UIImage (SwiftUI's Image shows only the first frame).
struct AnimatedImageView: UIViewRepresentable {
    let image: UIImage
    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }
    func updateUIView(_ view: UIImageView, context: Context) {
        if view.image !== image { view.image = image }
    }
}

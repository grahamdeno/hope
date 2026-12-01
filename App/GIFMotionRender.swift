import CoreGraphics
import CoreVideo
import Foundation
import Vision
import HopeCore

/// The phone side of GIF motion (build 19): CGImage <-> RGBAImage, optical flow from Vision, and
/// the Warp and In-between renders. No UIKit, so Tools/MotionBench runs this same file on a Mac. All of it runs on the CPU and Vision on this phone; none of it
/// uses the picture model, so it never holds the image pipeline.
enum GIFMotionRender {
    /// Longest side motion frames are made at (the chat GIF size).
    static let side = ChatGIF.frameSide

    struct Unreadable: LocalizedError { var errorDescription: String? { "The picture couldn't be read." } }

    // MARK: Pictures

    static func rgba(_ image: CGImage, maxSide: Int = side) -> RGBAImage? {
        let scale = min(1, Double(maxSide) / Double(max(image.width, image.height)))
        let w = max(2, Int((Double(image.width) * scale).rounded())), h = max(2, Int((Double(image.height) * scale).rounded()))
        return rgba(image, width: w, height: h)
    }

    /// Drawn (center crop) into exactly w x h.
    static func rgba(_ image: CGImage, width w: Int, height h: Int) -> RGBAImage? {
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            let fill = max(Double(w) / Double(image.width), Double(h) / Double(image.height))
            let dw = Double(image.width) * fill, dh = Double(image.height) * fill
            ctx.draw(image, in: CGRect(x: (Double(w) - dw) / 2, y: (Double(h) - dh) / 2, width: dw, height: dh))
            return true
        }
        return ok ? RGBAImage(width: w, height: h, pixels: pixels) : nil
    }

    static func cgImage(_ image: RGBAImage) -> CGImage? {
        let data = Data(image.pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Warp

    /// One picture, warped over a seamless loop. `mask` is 0...1 at the picture's size (his painting), or nil.
    static func warp(_ image: CGImage, preset: MotionWarp.Preset, strength: Float, mask: MotionMask?,
                     frames: Int = 24, progress: @escaping @Sendable (Double) -> Void) async throws -> [CGImage] {
        try await Task.detached(priority: .userInitiated) {
            guard let source = rgba(image) else { throw Unreadable() }
            let painted = mask?.raster(width: source.width, height: source.height)
            let made = MotionWarp.frames(of: source, settings: .init(preset: preset, strength: strength, frames: frames, mask: painted)) { fraction in
                progress(fraction)
                return !Task.isCancelled
            }
            try Task.checkCancellation()
            return made.compactMap(cgImage)
        }.value
    }

    // MARK: In-between

    /// Keyframes with in-betweens along Vision's optical flow; `loop` fills between the last and the first too.
    static func inBetween(_ keys: [CGImage], inBetweens: Int = FrameInterpolation.defaultInBetweens, loop: Bool,
                          progress: @escaping @Sendable (Double) -> Void) async throws -> (frames: [CGImage], flowPairs: Int) {
        try await Task.detached(priority: .userInitiated) {
            guard let first = keys.first, let size = rgba(first) else { throw Unreadable() }
            let w = size.width, h = size.height
            let frames = keys.compactMap { rgba($0, width: w, height: h) }
            guard frames.count >= 2 else { throw Unreadable() }
            var withFlow = 0
            let made = FrameInterpolation.sequence(frames, inBetweens: inBetweens, loop: loop, flows: { a, b in
                guard !Task.isCancelled, let f01 = flow(from: a, to: b), let f10 = flow(from: b, to: a) else { return nil }
                withFlow += 1
                return (FrameInterpolation.oriented(f01, from: a, to: b), FrameInterpolation.oriented(f10, from: b, to: a))
            }, progress: { fraction in
                progress(fraction)
                return !Task.isCancelled
            })
            try Task.checkCancellation()
            return (made.compactMap(cgImage), withFlow)
        }.value
    }

    /// Dense optical flow from a to b with Vision (on this phone), at the pictures' size. Nil if
    /// Vision can't (the Simulator, for one); that pair is then blended instead.
    /// Where the last measured flow came from ("Vision", or "plain Swift" with Vision's reason), for the bench.
    nonisolated(unsafe) static var lastFlowSource = ""

    /// Motion from a to b: Vision when it can, else the plain-Swift estimate (never nil for
    /// same-size pictures), so in-betweens follow the motion on every phone.
    static func flow(from a: RGBAImage, to b: RGBAImage) -> FlowField? {
        do {
            let field = try visionFlow(from: a, to: b)
            lastFlowSource = "Vision"
            return field
        } catch {
            guard a.width == b.width, a.height == b.height else { return nil }
            lastFlowSource = "plain Swift (Vision: \(error.localizedDescription))"
            return OpticalFlow.estimate(from: a, to: b)
        }
    }

    static func visionFlow(from a: RGBAImage, to b: RGBAImage) throws -> FlowField {
        guard let ca = cgImage(a), let cb = cgImage(b) else { throw Unreadable() }
        let request = VNGenerateOpticalFlowRequest(targetedCGImage: cb, options: [:])
        request.computationAccuracy = .high
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        try VNImageRequestHandler(cgImage: ca, options: [:]).perform([request])
        guard let buffer = request.results?.first?.pixelBuffer else { throw Unreadable() }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let fw = CVPixelBufferGetWidth(buffer), fh = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), fw > 1, fh > 1,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_TwoComponent32Float else { throw Unreadable() }
        var dx = [Float](repeating: 0, count: fw * fh), dy = dx
        for y in 0..<fh {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: Float.self)
            for x in 0..<fw {
                let u = line[x * 2], v = line[x * 2 + 1]
                dx[y * fw + x] = u.isFinite ? u : 0
                dy[y * fw + x] = v.isFinite ? v : 0
            }
        }
        // Vision's vectors are in its own buffer's pixels; resized brings them to the picture's.
        return FlowField(width: fw, height: fh, dx: dx, dy: dy).resized(width: a.width, height: a.height)
    }
}

/// Where he painted "move here", as strokes in 0...1 picture coordinates (kept only while the
/// GIF maker is open).
struct MotionMask: Equatable, Sendable {
    struct Dab: Equatable, Sendable { var x: Double; var y: Double; var radius: Double }
    var dabs: [Dab] = []
    var isEmpty: Bool { dabs.isEmpty }

    /// 0...1 per pixel at w x h (soft edges come from MotionWarp's blur).
    func raster(width w: Int, height h: Int) -> [Float]? {
        guard !dabs.isEmpty else { return nil }
        var out = [Float](repeating: 0, count: w * h)
        let short = Double(min(w, h))
        for dab in dabs {
            let cx = dab.x * Double(w), cy = dab.y * Double(h), r = max(1, dab.radius * short)
            let x0 = max(0, Int(cx - r)), x1 = min(w - 1, Int(cx + r)), y0 = max(0, Int(cy - r)), y1 = min(h - 1, Int(cy + r))
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 {
                for x in x0...x1 where hypot(Double(x) - cx, Double(y) - cy) <= r { out[y * w + x] = 1 }
            }
        }
        return out
    }
}

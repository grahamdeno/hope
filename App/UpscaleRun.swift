import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import Foundation
import HopeCore

/// Runs the compiled upscaler over a picture, tile by tile (`Upscale.spans`), and returns it at
/// `Upscale.keptScale` times its size. Call only with the photo and chat models unloaded (one model
/// in memory at a time). Loads the model for the call and lets it go after. Used by the app and by
/// the CI image smoke check (symlinked), so it touches nothing app-only.
enum UpscaleRun {
    struct Failure: LocalizedError {
        var text: String
        var errorDescription: String? { text }
    }

    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// `shouldStop` is asked between tiles; returning true throws CancellationError.
    static func upscale(_ image: CGImage, model folder: URL, computeUnits: MLComputeUnits = .cpuAndNeuralEngine,
                        shouldStop: () -> Bool = { false },
                        progress: (Int, Int) -> Void = { _, _ in }) throws -> CGImage {
        let width = image.width, height = image.height
        let xs = Upscale.spans(length: width), ys = Upscale.spans(length: height)
        guard !xs.isEmpty, !ys.isEmpty else { throw Failure(text: "the picture is smaller than one tile") }
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        let model = try MLModel(contentsOf: folder.appending(path: Upscale.compiledName), configuration: config)

        let s = Upscale.scale
        let bigW = width * s, bigH = height * s
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: bigW, height: bigH, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw Failure(text: "no room for the larger picture")
        }
        let total = xs.count * ys.count
        var done = 0
        for y in ys {
            for x in xs {
                if shouldStop() { throw CancellationError() }
                let tileRect = CGRect(x: x.origin, y: y.origin, width: Upscale.tile, height: Upscale.tile)
                guard let tile = image.cropping(to: tileRect) else { throw Failure(text: "a tile couldn't be cut") }
                let input = try MLFeatureValue(cgImage: tile, pixelsWide: Upscale.tile, pixelsHigh: Upscale.tile,
                                               pixelFormatType: kCVPixelFormatType_32BGRA, options: nil)
                let output = try autoreleasepool {
                    try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [Upscale.inputName: input]))
                }
                guard let buffer = output.featureValue(for: Upscale.outputName)?.imageBufferValue else {
                    throw Failure(text: "the upscaler gave no picture")
                }
                // The kept part of this tile, in the tile's 4x pixels (origin top left).
                let keep = CGRect(x: (x.keepStart - x.origin) * s, y: (y.keepStart - y.origin) * s,
                                  width: (x.keepEnd - x.keepStart) * s, height: (y.keepEnd - y.keepStart) * s)
                let big = CIImage(cvPixelBuffer: buffer)
                let tileH = big.extent.height
                // Core Image's origin is at the bottom left.
                let ciKeep = CGRect(x: keep.minX, y: tileH - keep.maxY, width: keep.width, height: keep.height)
                guard let part = context.createCGImage(big, from: ciKeep) else { throw Failure(text: "a tile couldn't be read") }
                // CGContext's origin is at the bottom left too.
                let target = CGRect(x: x.keepStart * s, y: bigH - y.keepEnd * s, width: Int(keep.width), height: Int(keep.height))
                canvas.draw(part, in: target)
                done += 1
                progress(done, total)
            }
        }
        guard let large = canvas.makeImage() else { throw Failure(text: "the larger picture couldn't be made") }
        // Keep it at keptScale x: scaled down from 4x with high-quality filtering.
        let keptW = width * Upscale.keptScale, keptH = height * Upscale.keptScale
        guard let small = CGContext(data: nil, width: keptW, height: keptH, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw Failure(text: "no room for the finished picture")
        }
        small.interpolationQuality = .high
        small.draw(large, in: CGRect(x: 0, y: 0, width: keptW, height: keptH))
        guard let finished = small.makeImage() else { throw Failure(text: "the finished picture couldn't be made") }
        return finished
    }
}

import Foundation
import AVFoundation
import CoreGraphics
import HopeCore

/// A short video (a Reddit clip) made into a GIF on the phone, within `VideoGIFLimits` (8 s,
/// 10 fps, 480 px on the long side), one frame at a time, so a long or large clip never fills memory.
enum VideoGIF {
    enum Failure: LocalizedError {
        case unreadable
        var errorDescription: String? { "That video couldn't be read." }
    }

    static func make(from file: URL) async throws -> Data {
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.unreadable }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let shown = natural.applying(transform)
        let size = VideoGIFLimits.size(width: Int(Swift.abs(shown.width)), height: Int(Swift.abs(shown.height)))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: size.width, height: size.height)
        let tolerance = CMTime(seconds: 0.5 / VideoGIFLimits.fps, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var frames: [CGImage] = []
        for t in VideoGIFLimits.times(duration: duration) {
            try Task.checkCancellation()
            if let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image {
                frames.append(image)
            }
        }
        guard !frames.isEmpty else { throw Failure.unreadable }
        let delays = Array(repeating: 1 / VideoGIFLimits.fps, count: frames.count)
        guard let data = GIFTools.encode(GIFTools.Frames(images: frames, delays: delays, loops: 0)) else { throw Failure.unreadable }
        return data
    }
}

import Foundation

/// The photo upscaler (Graham's go, 2026-12-04): Real-ESRGAN x4plus anime 6B (BSD-3-Clause,
/// xinntao/Real-ESRGAN), converted to Core ML as a 256 x 256 tile in, 1024 x 1024 tile out. It runs
/// after the photo model has been let go, tile by tile, and the result is kept at twice the drawn
/// size. Downloaded once from his private `upscaler-v1` release. Pure planning here, tested on Linux.
public enum Upscale {
    public static let tag = "upscaler-v1"
    public static let manifestAsset = "upscaler.json"
    public static let package = "Upscaler.mlpackage"
    public static let compiledName = "Upscaler.mlmodelc"
    public static let inputName = "image"
    public static let outputName = "upscaled"

    /// Model tile size (input) and its scale.
    public static let tile = 256
    public static let scale = 4
    /// Pixels on each side of a tile that are drawn but not kept (where tiles meet), so no seam shows.
    public static let overlap = 16
    /// The finished photo is this many times the drawn size (the 4x result scaled down: sharper
    /// lines than drawing at 2x, a quarter of the storage of 4x).
    public static let keptScale = 2

    /// One tile along one axis: where it starts in the input and which part of it is kept, all in
    /// input pixels. Kept parts abut and cover 0..<length exactly.
    public struct Span: Equatable, Sendable {
        public let origin: Int
        public let keepStart: Int
        public let keepEnd: Int
    }

    /// Tiles along one axis of `length` pixels. Empty when the length is shorter than a tile.
    public static func spans(length: Int, tile: Int = Upscale.tile, overlap: Int = Upscale.overlap) -> [Span] {
        guard length >= tile, tile > 2 * overlap else { return [] }
        let step = tile - 2 * overlap
        var origins: [Int] = []
        var x = 0
        while true {
            let origin = min(x, length - tile)
            origins.append(origin)
            if origin + tile >= length { break }
            x += step
        }
        var spans: [Span] = []
        for (i, origin) in origins.enumerated() {
            let start = i == 0 ? 0 : spans[i - 1].keepEnd
            let end = i == origins.count - 1 ? length : origin + tile - overlap
            spans.append(Span(origin: origin, keepStart: start, keepEnd: end))
        }
        return spans
    }

    /// Number of model calls for a picture, for the log and the estimate.
    public static func tileCount(width: Int, height: Int) -> Int {
        spans(length: width).count * spans(length: height).count
    }

    /// The release's list: the Core ML package's files, each with size and SHA-256.
    public struct Manifest: Codable, Sendable, Equatable {
        public let format: Int
        public let name: String
        public let tile: Int
        public let scale: Int
        public let files: [PrivateModelManifest.File]

        public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

        public var problems: [String] {
            var found: [String] = []
            if format != 1 { found.append("unknown format \(format)") }
            if tile != Upscale.tile || scale != Upscale.scale { found.append("tile \(tile) x\(scale) isn't what this build uses") }
            for file in files where file.path.hasPrefix("/") || file.path.split(separator: "/").contains("..") || file.path.isEmpty {
                found.append("bad path \(file.path)")
            }
            if !files.contains(where: { $0.path.hasPrefix(Upscale.package + "/") }) { found.append("missing \(Upscale.package)") }
            return found
        }
    }
}

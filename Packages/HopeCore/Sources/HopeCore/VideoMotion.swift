import Foundation

/// The optional on-device video model for GIFs (build 19): AnimateDiff-Lightning (4 steps, no
/// guidance) on Stable Diffusion 1.5, converted to Core ML for 16 frames at 384x512. It starts every
/// frame from his picture (image to video) and draws the motion. Downloaded only when he asks, from
/// his private `video-v3` release; the app never calls out at runtime.
public enum VideoMotion {
    public static let tag = "video-v3"
    public static let manifestAsset = "video.json"

    public static let frames = 16
    public static let width = 384
    public static let height = 512
    /// Seconds per frame (the motion module was trained at about 8 fps).
    public static let frameDelay = 0.1
    /// How far from his picture it may wander: 0.75 starts 3 of the 4 steps from it.
    public static let strength = 0.75

    /// Words added to the photo's description for motion (no people words; the photo's own
    /// description already went through the adult-only rules).
    public static let motionWords = "gentle natural motion, smooth movement"

    /// The prompt for a video of his photo: the photo's description (refused if it mentions a minor)
    /// plus the motion words, kept within CLIP's 77 tokens by the tokenizer.
    /// What the AI video is doing at a progress fraction (as VideoPipeline reports it), for the
    /// GIF maker and the Jobs screen.
    public static func stageText(_ fraction: Double) -> String {
        let steps = Schedule().timesteps.count
        switch fraction {
        case ..<0.04: return "Reading the words"
        case ..<0.08: return "Reading the picture"
        case ..<0.78:
            let step = min(steps, Int((fraction - 0.08) / 0.7 * Double(steps)) + 1)
            return "Drawing the motion, step \(step) of \(steps)"
        case ..<1: return "Finishing frame \(min(frames, Int((fraction - 0.78) / 0.22 * Double(frames)) + 1)) of \(frames)"
        default: return "Writing the GIF"
        }
    }

    public static func prompt(description: String) -> String? {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if ImagePrompt.mentionsMinor(trimmed) { return nil }
        return trimmed.isEmpty ? motionWords : trimmed + ", " + motionWords
    }

    /// Euler (discrete, "trailing" spacing, linear betas), as AnimateDiff-Lightning was distilled with.
    public struct Schedule: Sendable, Equatable {
        public let timesteps: [Int]
        /// One more than timesteps; the last is 0.
        public let sigmas: [Double]

        public init(steps: Int = 4, strength: Double = VideoMotion.strength, trainSteps: Int = 1000,
                    betaStart: Double = 0.00085, betaEnd: Double = 0.012) {
            var alphasCumprod: [Double] = []
            var product = 1.0
            for i in 0..<trainSteps {
                let beta = betaStart + (betaEnd - betaStart) * Double(i) / Double(trainSteps - 1)
                product *= 1 - beta
                alphasCumprod.append(product)
            }
            // trailing: round(arange(train, 0, -train/steps)) - 1
            let ratio = Double(trainSteps) / Double(steps)
            let all = (0..<steps).map { Int((Double(trainSteps) - Double($0) * ratio).rounded()) - 1 }
            let keep = min(steps, max(1, Int(Double(steps) * strength)))
            let used = Array(all.suffix(keep))
            timesteps = used
            sigmas = used.map { t in ((1 - alphasCumprod[t]) / alphasCumprod[t]).squareRoot() } + [0]
        }

        /// The model input scale at step i: 1 / sqrt(sigma^2 + 1).
        public func inputScale(_ i: Int) -> Double { 1 / (sigmas[i] * sigmas[i] + 1).squareRoot() }
    }

    /// One Euler step in place: x += (sigma_next - sigma) * eps.
    public static func step(_ x: inout [Float], eps: [Float], schedule: Schedule, index i: Int) {
        let d = Float(schedule.sigmas[i + 1] - schedule.sigmas[i])
        for k in x.indices { x[k] += d * eps[k] }
    }

    /// A seeded normal generator (Box-Muller over SplitMix64) so a retry with the same seed matches.
    public struct Noise {
        private var state: UInt64
        private var spare: Float?
        public init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        public mutating func normal() -> Float {
            if let s = spare { spare = nil; return s }
            let u1 = max(Double(next() >> 11) / Double(1 << 53), 1e-12), u2 = Double(next() >> 11) / Double(1 << 53)
            let r = (-2 * log(u1)).squareRoot()
            spare = Float(r * sin(2 * .pi * u2))
            return Float(r * cos(2 * .pi * u2))
        }
    }

    /// The release's list of files (checked one by one) and the model's fixed shape.
    public struct Manifest: Codable, Sendable, Equatable {
        public let format: Int
        public let name: String
        public let frames: Int
        public let width: Int
        public let height: Int
        public let files: [PrivateModelManifest.File]

        public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

        /// Core ML packages to compile on the phone, by top-level folder.
        public var packages: [String] {
            Array(Set(files.compactMap { file in
                file.path.split(separator: "/").first.map(String.init).flatMap { $0.hasSuffix(".mlpackage") ? $0 : nil }
            })).sorted()
        }

        public static let required = ["VideoUnet16.mlpackage", "VideoEncoder.mlpackage", "VideoDecoder.mlpackage", "TextEncoder.mlpackage"]

        public var problems: [String] {
            var found: [String] = []
            if format != 1 { found.append("unknown format \(format)") }
            if frames != VideoMotion.frames || width != VideoMotion.width || height != VideoMotion.height {
                found.append("shape \(frames)x\(width)x\(height) isn't what this build draws")
            }
            for file in files where file.path.hasPrefix("/") || file.path.split(separator: "/").contains("..") || file.path.isEmpty {
                found.append("bad path \(file.path)")
            }
            for part in Self.required where !packages.contains(part) { found.append("missing \(part)") }
            for extra in ["vocab.json", "merges.txt"] where !files.contains(where: { $0.path == extra }) { found.append("missing \(extra)") }
            return found
        }
    }
}

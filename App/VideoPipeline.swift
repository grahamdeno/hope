import CoreGraphics
import CoreML
import Foundation
import StableDiffusion
import HopeCore

/// The model calls, one model in memory at a time: text encoder, image encoder, the 16-frame UNet
/// for 3 steps, then the decoder frame by frame.
struct VideoPipeline {
    let folder: URL
    var computeUnits: MLComputeUnits = .cpuAndGPU

    struct Problem: LocalizedError {
        var text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    /// Seconds per stage of the last run (text, encode, each step, decode), for the bench.
    final class Timings: @unchecked Sendable {
        var stages: [(String, Double)] = []
        /// Value checks along the way (bench only): ranges that show which model went wrong.
        var notes: [String] = []
        var roundTrip: [Float] = []
    }

    static func stats(_ v: [Float]) -> String {
        guard !v.isEmpty else { return "empty" }
        var lo = Float.infinity, hi = -Float.infinity, sum: Double = 0, sq: Double = 0, bad = 0
        for x in v {
            if !x.isFinite { bad += 1; continue }
            lo = min(lo, x); hi = max(hi, x); sum += Double(x); sq += Double(x) * Double(x)
        }
        let n = Double(v.count - bad), mean = sum / max(n, 1)
        let std = (max(sq / max(n, 1) - mean * mean, 0)).squareRoot()
        return String(format: "min %.3f max %.3f mean %.3f std %.3f nonfinite %d", lo, hi, mean, std, bad)
    }
    var timings: Timings?

    private func config() -> MLModelConfiguration {
        let c = MLModelConfiguration()
        c.computeUnits = computeUnits
        return c
    }

    private func load(_ name: String) throws -> MLModel {
        try MLModel(contentsOf: folder.appending(path: name + ".mlmodelc", directoryHint: .isDirectory), configuration: config())
    }

    private static func array(_ values: [Float], shape: [Int]) throws -> MLMultiArray {
        MLMultiArray(MLShapedArray<Float32>(scalars: values, shape: shape))
    }

    private static func floats(_ value: MLFeatureValue?) throws -> [Float] {
        guard let array = value?.multiArrayValue else { throw VideoPipeline.Problem("The video model gave no answer.") }
        return MLShapedArray<Float32>(converting: array).scalars
    }

    /// Between model calls the video can step aside (his message waiting, Hope in the background,
    /// his job order): `shouldYield` asks, the pipeline lets go of its model, then `yield` waits
    /// until it may go on. A model call that fails because Hope went to the background (no GPU
    /// there) is tried again after coming back.
    struct Gate: Sendable {
        var shouldYield: @Sendable () async -> Bool
        var yield: @Sendable () async throws -> Void
    }

    /// The model in memory (one at a time); dropped when the video steps aside.
    private final class Loaded: @unchecked Sendable {
        var name = ""
        var model: MLModel?
    }

    func run(picture: RGBAImage, prompt: String, seed: UInt64, gate: Gate? = nil,
             progress: @escaping @Sendable (Double) -> Void) async throws -> [CGImage] {
        let w = VideoMotion.width, h = VideoMotion.height, lw = w / 8, lh = h / 8, frames = VideoMotion.frames
        let plane = lw * lh
        let loaded = Loaded()
        func model(_ name: String) throws -> MLModel {
            if loaded.name == name, let m = loaded.model { return m }
            loaded.model = nil
            loaded.name = ""
            let m = try load(name)
            loaded.model = m
            loaded.name = name
            return m
        }
        /// Runs one model call, stepping aside first when asked, and once more after a failure
        /// that came from stepping aside (the background).
        func stage<T>(_ body: () throws -> T) async throws -> T {
            try Task.checkCancellation()
            if let gate, await gate.shouldYield() {
                loaded.model = nil; loaded.name = ""
                try await gate.yield()
            }
            do {
                return try autoreleasepool { try body() }
            } catch let error where !(error is CancellationError) {
                guard let gate, await gate.shouldYield() else { throw error }
                loaded.model = nil; loaded.name = ""
                try await gate.yield()
                return try autoreleasepool { try body() }
            }
        }

        var mark = Date()
        func lap(_ name: String) { timings?.stages.append((name, Date().timeIntervalSince(mark))); mark = Date() }
        // 1. Words to an embedding.
        progress(0.01)
        let embedding: MLShapedArray<Float32> = try await stage {
            let tokenizer = try BPETokenizer(mergesAt: folder.appending(path: "merges.txt"), vocabularyAt: folder.appending(path: "vocab.json"))
            let encoder = TextEncoder(tokenizer: tokenizer, modelAt: folder.appending(path: "TextEncoder.mlmodelc", directoryHint: .isDirectory),
                                      configuration: config())
            defer { encoder.unloadResources() }
            return try encoder.encode(prompt)
        }
        lap("text encoder")

        // 2. His picture to a latent.
        progress(0.04)
        var chw = [Float](repeating: 0, count: 3 * w * h)
        for i in 0..<(w * h) {
            for c in 0..<3 { chw[c * w * h + i] = Float(picture.pixels[i * 4 + c]) / 127.5 - 1 }
        }
        let imageInput = try Self.array(chw, shape: [1, 3, h, w])
        let latent: [Float] = try await stage {
            let out = try model("VideoEncoder").prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": imageInput]))
            return try Self.floats(out.featureValue(for: "latent"))
        }
        loaded.model = nil; loaded.name = ""
        guard latent.count == 4 * plane else { throw VideoPipeline.Problem("The picture encoder gave the wrong size.") }
        timings?.notes.append("embedding " + Self.stats(embedding.scalars) + " shape \(embedding.shape)")
        timings?.notes.append("latent " + Self.stats(latent))
        lap("image encoder")

        // 3. Every frame starts from his picture plus its own noise, then 3 Euler steps.
        let schedule = VideoMotion.Schedule()
        var noise = VideoMotion.Noise(seed: seed)
        var x = [Float](repeating: 0, count: 4 * frames * plane)
        let sigma0 = Float(schedule.sigmas[0])
        for c in 0..<4 {
            for f in 0..<frames {
                for p in 0..<plane {
                    x[(c * frames + f) * plane + p] = latent[c * plane + p] + sigma0 * noise.normal()
                }
            }
        }
        _ = try await stage { try model("VideoUnet16") }
        lap("UNet load")
        let hidden = MLMultiArray(embedding)
        for i in 0..<schedule.timesteps.count {
            progress(0.08 + 0.7 * Double(i) / Double(schedule.timesteps.count))
            let scale = Float(schedule.inputScale(i))
            let input = try Self.array(x.map { $0 * scale }, shape: [1, 4, frames, lh, lw])
            let t = try Self.array([Float(schedule.timesteps[i])], shape: [1])
            let eps: [Float] = try await stage {
                let out = try model("VideoUnet16").prediction(from: MLDictionaryFeatureProvider(dictionary: [
                    "sample": input, "timestep": t, "encoder_hidden_states": hidden,
                ]))
                return try Self.floats(out.featureValue(for: "noise_pred"))
            }
            guard eps.count == x.count else { throw VideoPipeline.Problem("The video model gave the wrong size.") }
            timings?.notes.append("step \(i + 1) t=\(schedule.timesteps[i]) sigma=\(schedule.sigmas[i]) scale=\(scale) eps " + Self.stats(eps))
            VideoMotion.step(&x, eps: eps, schedule: schedule, index: i)
            timings?.notes.append("step \(i + 1) x " + Self.stats(x))
            lap("UNet step \(i + 1) (16 frames)")
        }
        loaded.model = nil; loaded.name = ""

        // 4. Each frame's latent to a picture.
        var images: [CGImage] = []
        if let timings {
            let z0 = try Self.array(latent, shape: [1, 4, lh, lw])
            timings.roundTrip = try await stage {
                let out = try model("VideoDecoder").prediction(from: MLDictionaryFeatureProvider(dictionary: ["z": z0]))
                return try Self.floats(out.featureValue(for: "image"))
            }
            timings.notes.append("round trip (encode then decode his picture) " + Self.stats(timings.roundTrip))
        }
        for f in 0..<frames {
            progress(0.78 + 0.22 * Double(f) / Double(frames))
            var z = [Float](repeating: 0, count: 4 * plane)
            for c in 0..<4 { for p in 0..<plane { z[c * plane + p] = x[(c * frames + f) * plane + p] } }
            let zInput = try Self.array(z, shape: [1, 4, lh, lw])
            let rgb: [Float] = try await stage {
                let out = try model("VideoDecoder").prediction(from: MLDictionaryFeatureProvider(dictionary: ["z": zInput]))
                return try Self.floats(out.featureValue(for: "image"))
            }
            guard rgb.count == 3 * w * h else { throw VideoPipeline.Problem("The decoder gave the wrong size.") }
            if f == 0 { timings?.notes.append("frame 1 decoded " + Self.stats(rgb)) }
            var px = [UInt8](repeating: 255, count: w * h * 4)
            for i in 0..<(w * h) {
                for c in 0..<3 { px[i * 4 + c] = UInt8(min(max((rgb[c * w * h + i] + 1) * 127.5, 0), 255)) }
            }
            if let image = GIFMotionRender.cgImage(RGBAImage(width: w, height: h, pixels: px)) { images.append(image) }
        }
        loaded.model = nil; loaded.name = ""
        lap("decoder (16 frames)")
        progress(1)
        return images
    }
}

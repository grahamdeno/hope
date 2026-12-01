import Foundation
import CoreGraphics
import CoreML
import HopeCore

// ImageSmoke (CI only, never in the app).
//
//   ImageSmoke files <kind>                       prints "repo<TAB>remote path<TAB>local path" per file
//   ImageSmoke render <kind> <folder> [steps]     renders one picture and checks it
//   ImageSmoke te <folder> <folder>               compares the first text encoders of two models
//   ImageSmoke probe <kind> <folder>              runs each Core ML part once, reports NaNs
//
// <kind> is an ImageModelSpec.Kind raw value: sd15, sdxl, wai17, private. The render goes through
// the app's own ImageEngine with the model's own settings (steps can be lowered for CI time). Only
// numbers and a coarse text thumbnail are printed; the picture itself is never saved or uploaded.

/// Thresholds for a real picture. Measured on 0...255 luminance.
enum Bar {
    /// Pixel-level spread: below this the picture is close to one flat color.
    static let pixelStd = 18.0
    /// Spread of 16 x 16 block averages: below this there is no layout (no subject or background).
    static let layoutStd = 12.0
}

struct Stats {
    var width = 0, height = 0
    var mean = (r: 0.0, g: 0.0, b: 0.0)
    var pixelStd = 0.0
    var layoutStd = 0.0
    var edgeShare = 0.0
    var thumbnail: [String] = []
}

func measure(_ image: CGImage) -> Stats {
    let w = image.width, h = image.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    data.withUnsafeMutableBytes { raw in
        let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    var s = Stats()
    s.width = w; s.height = h
    var lum = [Double](repeating: 0, count: w * h)
    var sr = 0.0, sg = 0.0, sb = 0.0
    for i in 0..<(w * h) {
        let r = Double(data[i * 4]), g = Double(data[i * 4 + 1]), b = Double(data[i * 4 + 2])
        sr += r; sg += g; sb += b
        lum[i] = 0.299 * r + 0.587 * g + 0.114 * b
    }
    let n = Double(w * h)
    s.mean = (sr / n, sg / n, sb / n)
    func std(_ v: [Double]) -> Double {
        let m = v.reduce(0, +) / Double(v.count)
        return (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count)).squareRoot()
    }
    s.pixelStd = std(lum)
    func blocks(_ cols: Int, _ rows: Int) -> [Double] {
        var out = [Double](repeating: 0, count: cols * rows)
        for by in 0..<rows {
            for bx in 0..<cols {
                var sum = 0.0, count = 0.0
                for y in (by * h / rows)..<((by + 1) * h / rows) {
                    for x in (bx * w / cols)..<((bx + 1) * w / cols) { sum += lum[y * w + x]; count += 1 }
                }
                out[by * cols + bx] = sum / max(count, 1)
            }
        }
        return out
    }
    s.layoutStd = std(blocks(16, 16))
    // Share of strong edges on a 128 x 128 average: real pictures have outlines, textures barely do.
    let small = blocks(128, 128)
    var edges = 0
    for y in 0..<127 {
        for x in 0..<127 {
            let v = small[y * 128 + x]
            if abs(small[y * 128 + x + 1] - v) + abs(small[(y + 1) * 128 + x] - v) > 24 { edges += 1 }
        }
    }
    s.edgeShare = Double(edges) / Double(127 * 127)
    let ramp = Array(" .:-=+*#%@")
    let thumb = blocks(48, 24)
    for row in 0..<24 {
        s.thumbnail.append(String(thumb[(row * 48)..<((row + 1) * 48)].map { ramp[min(9, Int($0 / 25.6))] }))
    }
    return s
}

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data(("ImageSmoke: " + text + "\n").utf8))
    exit(1)
}

let args = CommandLine.arguments
// "te <folder> <folder>" takes folders, not a kind.
guard args.count >= 3, let kind = ImageModelSpec.Kind(rawValue: args[1] == "te" ? "private" : args[2]) else {
    fail("usage: ImageSmoke files <kind> | render <kind> <folder> [steps]")
}
var spec = ImageModelCatalog.spec(kind)

switch args[1] {
case "files":
    for file in spec.files {
        print("\(spec.repo)\t\(spec.remotePath(file))\t\(file.path)")
    }
case "render":
    guard args.count >= 4 else { fail("render needs a folder") }
    let folder = URL(fileURLWithPath: args[3], isDirectory: true)
    if args.count >= 5, let steps = Int(args[4]), steps > 0 { spec.stepCount = steps }
    // Diagnosis only: compare a setting with the app's (the default run uses the app's exactly).
    let env = ProcessInfo.processInfo.environment
    if let karras = env["SMOKE_KARRAS"], !karras.isEmpty { spec.karras = karras == "1" }
    switch env["SMOKE_UNITS"] ?? "" {
    case "cpuOnly": ImageEngine.computeUnits = .cpuOnly
    case "cpuAndGPU": ImageEngine.computeUnits = .cpuAndGPU
    case "all": ImageEngine.computeUnits = .all
    default: break
    }
    print("compute units: \(env["SMOKE_UNITS"].flatMap { $0.isEmpty ? nil : $0 } ?? "cpuAndNeuralEngine (as in the app)")")
    // A plain, neutral prompt with an obvious subject, through the same prompt rules as the app.
    let prompt = spec.illustrated
        ? "masterpiece, best quality, a red apple on a wooden table, still life, soft daylight"
        : "a red apple on a wooden table, still life photo, soft daylight"
    let negative = "lowres, blurry, text, watermark"
    print("model: \(spec.displayName) (\(kind.rawValue)), \(spec.imageSize) px, \(spec.stepCount) steps, CFG \(spec.guidanceScale), karras \(spec.karras), latent scale \(spec.latentScale)")
    print("prompt: \(prompt)")
    let started = Date()
    let nonFinite = NonFinite()
    let image: CGImage
    do {
        image = try await ImageEngine.shared.render(
            spec: spec, folder: folder, prompt: prompt, negative: negative, seed: 42,
            progress: { fraction in
                let percent = Int(fraction * 100)
                if percent % 25 == 0 { print("progress \(percent)%") }
            },
            latentsFinite: { finite in nonFinite.record(finite) }
        )
    } catch {
        fail("render failed: \(error.localizedDescription)")
    }
    let s = measure(image)
    print(String(format: "seconds: %.0f", Date().timeIntervalSince(started)))
    print("size: \(s.width) x \(s.height)")
    print(String(format: "mean RGB: %.0f %.0f %.0f", s.mean.r, s.mean.g, s.mean.b))
    print(String(format: "pixel std: %.1f (bar %.0f)", s.pixelStd, Bar.pixelStd))
    print(String(format: "layout std (16x16 blocks): %.1f (bar %.0f)", s.layoutStd, Bar.layoutStd))
    print(String(format: "edge share: %.3f", s.edgeShare))
    print("NaN or inf in latents: \(nonFinite.seen)" + (nonFinite.firstStep.map { " (first after step \($0))" } ?? ""))
    print("thumbnail (luminance, 48 x 24):")
    for line in s.thumbnail { print("|" + line + "|") }
    var problems: [String] = []
    if nonFinite.seen { problems.append("NaN or inf in the latents") }
    if s.pixelStd < Bar.pixelStd { problems.append("near-uniform picture") }
    if s.layoutStd < Bar.layoutStd { problems.append("no layout (a texture, no subject)") }
    if !problems.isEmpty { fail("\(kind.rawValue): " + problems.joined(separator: ", ")) }
    print("PASS \(kind.rawValue)")
case "te":
    // Compares the first text encoder (CLIP-L) of two SDXL-family folders on the same tokens. The
    // private model's first text encoder carries WAI-Illustrious v17's weights unchanged (its LoRA
    // has no text-encoder part), so it has to match the public WAI v17 one.
    guard args.count >= 4 else { fail("te needs two folders") }
    let a = URL(fileURLWithPath: args[2], isDirectory: true), b = URL(fileURLWithPath: args[3], isDirectory: true)
    func hidden(_ folder: URL) throws -> [Float] {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: folder.appending(path: "TextEncoder.mlmodelc"), configuration: config)
        let ids = try MLMultiArray(shape: [1, 77], dataType: .float32)
        let tokens: [Float] = [49406, 320, 736, 3055, 525, 320, 9057, 2175, 49407]
        for i in 0..<77 { ids[i] = NSNumber(value: i < tokens.count ? tokens[i] : 49407) }
        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input_ids": MLFeatureValue(multiArray: ids)]))
        guard let array = out.featureValue(for: "hidden_embeds")?.multiArrayValue else { fail("no hidden_embeds") }
        return (0..<array.count).map { array[$0].floatValue }
    }
    do {
        let x = try hidden(a), y = try hidden(b)
        guard x.count == y.count else { fail("different output sizes") }
        var dot = 0.0, nx = 0.0, ny = 0.0, maxDiff = 0.0
        for i in 0..<x.count {
            dot += Double(x[i] * y[i]); nx += Double(x[i] * x[i]); ny += Double(y[i] * y[i])
            maxDiff = max(maxDiff, Double(abs(x[i] - y[i])))
        }
        let cosine = dot / max(1e-9, (nx * ny).squareRoot())
        print(String(format: "first text encoder, %@ vs %@: cosine %.4f, max difference %.3f", a.lastPathComponent, b.lastPathComponent, cosine, maxDiff))
        if !(cosine > 0.98) { fail("the first text encoder doesn't match WAI-Illustrious v17 (cosine \(String(format: "%.4f", cosine)))") }
        print("PASS text encoder")
    } catch {
        fail("text encoder: \(error.localizedDescription)")
    }
case "probe":
    // Runs each Core ML model of the folder once on its own with simple inputs and reports whether
    // its outputs are finite, to find which part makes NaNs.
    guard args.count >= 4 else { fail("probe needs a folder") }
    let folder = URL(fileURLWithPath: args[3], isDirectory: true)
    let unitsName = ProcessInfo.processInfo.environment["SMOKE_UNITS"] ?? ""
    let units: MLComputeUnits = unitsName == "cpuOnly" ? .cpuOnly : unitsName == "cpuAndGPU" ? .cpuAndGPU : .cpuAndNeuralEngine
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".mlmodelc") }.sorted()
    for name in names where !name.hasPrefix("VAEEncoder") && !name.hasPrefix("Safety") {
        do {
            let config = MLModelConfiguration()
            config.computeUnits = units
            let model = try MLModel(contentsOf: folder.appending(path: name), configuration: config)
            var inputs: [String: MLFeatureValue] = [:]
            for (key, description) in model.modelDescription.inputDescriptionsByName {
                guard let constraint = description.multiArrayConstraint else { continue }
                let shape = constraint.shape
                let array = try MLMultiArray(shape: shape, dataType: constraint.dataType)
                var rng = SystemRandomNumberGenerator()
                for i in 0..<array.count {
                    let value: Double
                    if key == "input_ids" {
                        let tokens: [Double] = [49406, 320, 736, 3055, 525, 320, 9057, 2175, 49407]
                        value = i < tokens.count ? tokens[i] : 49407
                    } else if key.contains("timestep") {
                        value = 500
                    } else if key == "time_ids" {
                        value = [1024, 1024, 0, 0, 1024, 1024][i % 6]
                    } else {
                        // Roughly normal values.
                        let u1 = Double.random(in: 0.0001...1, using: &rng), u2 = Double.random(in: 0...1, using: &rng)
                        value = (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2) * (key.contains("hidden") || key.contains("embeds") ? 0.5 : 1)
                    }
                    array[i] = NSNumber(value: value)
                }
                inputs[key] = MLFeatureValue(multiArray: array)
            }
            let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs))
            for key in out.featureNames.sorted() {
                guard let array = out.featureValue(for: key)?.multiArrayValue else { continue }
                var bad = 0, sum = 0.0, sq = 0.0
                for i in 0..<array.count {
                    let v = array[i].doubleValue
                    if v.isFinite { sum += v; sq += v * v } else { bad += 1 }
                }
                let n = Double(max(1, array.count - bad))
                print(String(format: "%@ -> %@: %d values, %d not finite, mean %.4f, std %.4f", name, key, array.count, bad, sum / n, (sq / n - (sum / n) * (sum / n)).squareRoot()))
            }
        } catch {
            print("\(name): \(error.localizedDescription)")
        }
    }
default:
    fail("unknown command \(args[1])")
}

final class NonFinite: @unchecked Sendable {
    private(set) var seen = false
    private(set) var firstStep: Int?
    private var steps = 0
    func record(_ finite: Bool) {
        steps += 1
        if !finite, !seen { seen = true; firstStep = steps }
    }
}

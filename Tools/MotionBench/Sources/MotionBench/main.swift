import CoreGraphics
import CoreML
import Darwin
import Foundation
import ImageIO
import HopeCore

// motionbench flow                      Vision flow + in-betweens on a synthetic moving pattern; warp timing
// motionbench video <packages> <png>    compiles the video model's packages, runs the app's VideoPipeline
func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
}
final class Peak: @unchecked Sendable {
    var mb = 0.0
    private var timer: DispatchSourceTimer?
    func start() {
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now(), repeating: .milliseconds(100))
        t.setEventHandler { [weak self] in self.map { $0.mb = max($0.mb, footprintMB()) } }
        t.resume(); timer = t
    }
}
func fail(_ s: String) -> Never { print("FAIL " + s); exit(1) }

/// A neutral textured pattern (no people) with a bright disc at `cx`.
func pattern(_ w: Int, _ h: Int, disc cx: Double) -> RGBAImage {
    RGBAImage(width: w, height: h) { x, y in
        let px = Double(x), py = Double(y), half = Double(h) / 2
        let d: Double = hypot(px - cx, py - half)
        if d < Double(h) / 6 { return (235, 190, 60) }
        let wave: Double = sin(px * 0.21) * cos(py * 0.17)
        let v: Double = 70 + 30 * wave
        return (UInt8(v), UInt8(v + 15), UInt8(v + 40))
    }
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "flow":
    let w = 384, h = 512
    let a = pattern(w, h, disc: 120), b = pattern(w, h, disc: 170), mid = pattern(w, h, disc: 145)
    var t0 = Date()
    guard let f01 = GIFMotionRender.flow(from: a, to: b), let f10 = GIFMotionRender.flow(from: b, to: a) else { fail("Vision gave no optical flow") }
    let flowSeconds = Date().timeIntervalSince(t0) / 2
    let o01 = FrameInterpolation.oriented(f01, from: a, to: b), o10 = FrameInterpolation.oriented(f10, from: b, to: a)
    let sign = o01.dx == f01.dx ? "as given" : "negated"
    // The disc's centre moved +50 px: the measured flow there should say so.
    let centre = (h / 2) * w + 120
    t0 = Date()
    let made = FrameInterpolation.frame(a, b, f01: o01, f10: o10, t: 0.5)
    let frameSeconds = Date().timeIntervalSince(t0)
    let blend = FrameInterpolation.frame(a, b, f01: .zero(width: w, height: h), f10: .zero(width: w, height: h), t: 0.5)
    let errFlow = made.meanDifference(mid), errBlend = blend.meanDifference(mid)
    print(String(format: "FLOW Vision %dx%d %.2f s per pair, Vision sign %@, flow at disc centre dx %.1f dy %.1f (true +50, 0)",
                 w, h, flowSeconds, sign, o01.dx[centre], o01.dy[centre]))
    print(String(format: "INBETWEEN middle frame error vs truth %.2f (plain cross-fade %.2f), %.2f s per frame", errFlow, errBlend, frameSeconds))
    t0 = Date()
    let warp = MotionWarp.frames(of: pattern(512, 768, disc: 256), settings: .init(preset: .drip, strength: 0.6, frames: 24))
    print(String(format: "WARP drip 512x768 %d frames %.2f s", warp.count, Date().timeIntervalSince(t0)))
    guard errFlow < errBlend * 0.6 else { fail("in-between didn't follow the motion") }
    print("PASS flow: in-betweens follow the motion (error \(String(format: "%.1f", errFlow)) vs cross-fade \(String(format: "%.1f", errBlend)))")
case "video":
    let packages = URL(fileURLWithPath: args[2]), png = URL(fileURLWithPath: args[3])
    let compiled = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "video-compiled")
    try? FileManager.default.removeItem(at: compiled)
    try! FileManager.default.createDirectory(at: compiled, withIntermediateDirectories: true)
    for name in ["TextEncoder", "VideoEncoder", "VideoUnet16", "VideoDecoder"] {
        let t0 = Date()
        let out = try! MLModel.compileModel(at: packages.appending(path: name + ".mlpackage"))
        try! FileManager.default.moveItem(at: out, to: compiled.appending(path: name + ".mlmodelc"))
        print(String(format: "compiled %@ in %.1f s", name, Date().timeIntervalSince(t0)))
    }
    for extra in ["vocab.json", "merges.txt"] { try! FileManager.default.copyItem(at: packages.appending(path: extra), to: compiled.appending(path: extra)) }
    guard let src = CGImageSourceCreateWithURL(png as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
          let picture = GIFMotionRender.rgba(image, width: VideoMotion.width, height: VideoMotion.height) else { fail("test picture unreadable") }
    let units: MLComputeUnits = ProcessInfo.processInfo.environment["MOTION_UNITS"] == "cpu" ? .cpuOnly : .cpuAndGPU
    var pipeline = VideoPipeline(folder: compiled, computeUnits: units)
    let timings = VideoPipeline.Timings()
    pipeline.timings = timings
    let peak = Peak(); peak.start()
    let before = footprintMB()
    let t0 = Date()
    let frames: [CGImage]
    do {
        frames = try pipeline.run(picture: picture, prompt: VideoMotion.prompt(description: ProcessInfo.processInfo.environment["MOTION_SCENE"] ?? "still life photo")!, seed: 1234) { _ in }
    } catch { fail("video pipeline: \(error.localizedDescription)") }
    let total = Date().timeIntervalSince(t0)
    for (stage, seconds) in timings.stages { print(String(format: "STAGE %@ %.1f s", stage, seconds)) }
    print(String(format: "VIDEO %d frames %dx%d in %.1f s on %@, footprint before %.0f MB, peak %.0f MB",
                 frames.count, VideoMotion.width, VideoMotion.height, total, units == .cpuOnly ? "CPU" : "CPU+GPU", before, peak.mb))
    let rgba = frames.compactMap { GIFMotionRender.rgba($0, width: VideoMotion.width, height: VideoMotion.height) }
    guard rgba.count == VideoMotion.frames else { fail("expected 16 frames, got \(rgba.count)") }
    var steps: [Double] = []
    for i in 1..<rgba.count { steps.append(rgba[i].meanDifference(rgba[i - 1])) }
    let fromSource = rgba.map { $0.meanDifference(picture) }
    let luma: [Float] = rgba[0].luma()
    let count = Float(luma.count)
    let mean: Float = luma.reduce(0, +) / count
    var spread: Float = 0
    for value in luma { spread += (value - mean) * (value - mean) }
    let std: Float = (spread / count).squareRoot() * 255
    let meanStep: Double = steps.reduce(0, +) / Double(steps.count)
    let stepMin: Double = steps.min() ?? 0, stepMax: Double = steps.max() ?? 0
    let farMin: Double = fromSource.min() ?? 0, farMax: Double = fromSource.max() ?? 0
    print(String(format: "FRAMES first-frame luma std %.1f, frame-to-frame change %.1f..%.1f (mean %.1f), distance from his picture %.1f..%.1f",
                 Double(std), stepMin, stepMax, meanStep, farMin, farMax))
    guard std > 8, !std.isNaN else { fail("frames are flat or NaN") }
    guard meanStep > 0.3 else { fail("no motion between frames") }
    guard farMax < 60 else { fail("frames wandered away from the picture") }
    print("PASS video: 16 moving frames that stay with the picture")
default:
    print("usage: motionbench flow | video <packages> <png>")
}

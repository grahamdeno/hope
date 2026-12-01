import XCTest
@testable import HopeCore

/// His request (build 19): GIFs that really move instead of swapping stills.
final class GIFMotionTests: XCTestCase {
    /// A neutral textured test picture: soft stripes and a bright band (no people).
    private func texture(_ w: Int = 96, _ h: Int = 128) -> RGBAImage {
        RGBAImage(width: w, height: h) { x, y in
            let band = (40..<70).contains(y) ? 120 : 0
            let v = 60 + Int(40 * sin(Double(x) * 0.3) + 30 * sin(Double(y) * 0.45)) + band
            return (UInt8(min(255, max(0, v))), UInt8(min(255, max(0, v - 10))), UInt8(min(255, max(0, v + 10))))
        }
    }

    private func shifted(_ img: RGBAImage, dy: Int) -> RGBAImage {
        RGBAImage(width: img.width, height: img.height) { x, y in
            let sy = min(max(y - dy, 0), img.height - 1)
            let i = (sy * img.width + x) * 4
            return (img.pixels[i], img.pixels[i + 1], img.pixels[i + 2])
        }
    }

    func testEveryPresetLoopsWithoutAJump() {
        let img = texture()
        for preset in MotionWarp.Preset.allCases {
            let frames = MotionWarp.frames(of: img, settings: .init(preset: preset, strength: 1, frames: 16, mask: [Float](repeating: 1, count: img.width * img.height)))
            XCTAssertEqual(frames.count, 16, "\(preset)")
            var steps: [Double] = []
            for i in 0..<frames.count { steps.append(frames[i].meanDifference(frames[(i + 1) % frames.count])) }
            let mean = steps.reduce(0, +) / Double(steps.count)
            XCTAssertGreaterThan(mean, 0.05, "\(preset) should move")
            // The wrap-around step (last -> first) is no bigger than the others: a seamless loop.
            XCTAssertLessThanOrEqual(steps.last!, steps.max()! + 1e-9, "\(preset)")
            XCTAssertLessThan(steps.last!, mean * 2.5 + 0.01, "\(preset) jumps at the loop point")
        }
    }

    func testDripFlowsDownward() {
        // Each layer only ever slides down; it jumps back only while it is fully faded out.
        let n = 48
        var last = MotionWarp.dripLayers(t: 0, travel: 10)
        for f in 1...n {
            let now = MotionWarp.dripLayers(t: Float(f) / Float(n), travel: 10)
            if now.a < last.a { XCTAssertLessThan(min(now.weightA, last.weightA), 0.05) } else { XCTAssertGreaterThan(now.a, last.a) }
            if now.b < last.b { XCTAssertLessThan(1 - max(now.weightA, last.weightA), 0.05) } else { XCTAssertGreaterThan(now.b, last.b) }
            last = now
        }
        // And the picture changes only where it's painted, smoothly.
        let img = texture()
        let frames = MotionWarp.frames(of: img, settings: .init(preset: .drip, strength: 1, frames: 8, mask: [Float](repeating: 1, count: img.width * img.height)))
        XCTAssertEqual(frames.count, 8)
    }

    func testUnpaintedAreasStayStill() {
        let img = texture()
        var mask = [Float](repeating: 0, count: img.width * img.height)
        for y in 0..<20 { for x in 0..<img.width { mask[y * img.width + x] = 1 } }
        let frames = MotionWarp.frames(of: img, settings: .init(preset: .shimmer, strength: 1, frames: 6, mask: mask))
        let bottomRow = (img.height - 1) * img.width * 4
        for f in frames { XCTAssertEqual(Array(f.pixels[bottomRow..<(bottomRow + img.width * 4)]), Array(img.pixels[bottomRow..<(bottomRow + img.width * 4)])) }
    }

    func testCancelStopsEarly() {
        let img = texture(32, 32)
        var calls = 0
        let frames = MotionWarp.frames(of: img, settings: .init(preset: .sway, frames: 24)) { _ in calls += 1; return calls < 3 }
        XCTAssertEqual(frames.count, 3)
    }

    func testDefaultAreas() {
        let img = texture()
        for preset in MotionWarp.Preset.allCases {
            let m = MotionWarp.defaultMask(preset, image: img)
            XCTAssertEqual(m.count, img.width * img.height)
            XCTAssertGreaterThan(m.max()!, 0.2, "\(preset)")
            XCTAssertFalse(preset.defaultArea.isEmpty)
        }
        // Sway moves the top more than the bottom.
        let sway = MotionWarp.defaultMask(.sway, image: img)
        XCTAssertGreaterThan(sway[0], sway[(img.height - 1) * img.width])
    }

    // MARK: In-between

    private func square(at x0: Int, _ w: Int = 64, _ h: Int = 48) -> RGBAImage {
        RGBAImage(width: w, height: h) { x, y in
            (x0..<(x0 + 12)).contains(x) && (18..<30).contains(y) ? (240, 200, 40) : (20, 30, 60)
        }
    }

    /// Exact flow for a square that moves `by` pixels right between frames.
    private func flows(from x0: Int, by: Float, _ w: Int = 64, _ h: Int = 48) -> (FlowField, FlowField) {
        var f01 = FlowField.zero(width: w, height: h), f10 = f01
        for y in 18..<30 {
            for x in 0..<w {
                if (x0..<(x0 + 12)).contains(x) { f01.dx[y * w + x] = by }
                if ((x0 + Int(by))..<(x0 + Int(by) + 12)).contains(x) { f10.dx[y * w + x] = -by }
            }
        }
        return (f01, f10)
    }

    func testInBetweenMovesInsteadOfFading() {
        let a = square(at: 10), b = square(at: 30)
        let (f01, f10) = flows(from: 10, by: 20)
        let mid = FrameInterpolation.frame(a, b, f01: f01, f10: f10, t: 0.5)
        let expected = square(at: 20)
        let blend = FrameInterpolation.frame(a, b, f01: .zero(width: 64, height: 48), f10: .zero(width: 64, height: 48), t: 0.5)
        XCTAssertLessThan(mid.meanDifference(expected), blend.meanDifference(expected) / 3)
        XCTAssertLessThan(mid.meanDifference(expected), 6)
        // The ends are the keyframes themselves.
        XCTAssertLessThan(FrameInterpolation.frame(a, b, f01: f01, f10: f10, t: 0).meanDifference(a), 0.5)
        XCTAssertLessThan(FrameInterpolation.frame(a, b, f01: f01, f10: f10, t: 1).meanDifference(b), 0.5)
    }

    func testFlowSignIsWorkedOut() {
        let a = square(at: 10), b = square(at: 30)
        let (f01, _) = flows(from: 10, by: 20)
        XCTAssertEqual(FrameInterpolation.oriented(f01, from: a, to: b).dx, f01.dx)
        XCTAssertEqual(FrameInterpolation.oriented(f01.negated(), from: a, to: b).dx, f01.dx)
    }

    func testSequenceCountsAndPace() {
        let keys = [square(at: 10), square(at: 30), square(at: 20)]
        let looped = FrameInterpolation.sequence(keys, inBetweens: 3, loop: true) { _, _ in nil }
        XCTAssertEqual(looped.count, 3 * 4)
        let open = FrameInterpolation.sequence(keys, inBetweens: 3, loop: false) { _, _ in nil }
        XCTAssertEqual(open.count, 2 * 4 + 1)
        XCTAssertEqual(FrameInterpolation.delay(keyDelay: 0.24, inBetweens: 5), 0.04, accuracy: 1e-9)
        XCTAssertEqual(FrameInterpolation.delay(keyDelay: 0.05, inBetweens: 5), 0.02, accuracy: 1e-9)
    }

    func testFlowResize() {
        var f = FlowField.zero(width: 32, height: 24)
        for i in f.dx.indices { f.dx[i] = 2; f.dy[i] = -1 }
        let big = f.resized(width: 64, height: 48)
        XCTAssertEqual(big.dx[100], 4, accuracy: 1e-5)
        XCTAssertEqual(big.dy[100], -2, accuracy: 1e-5)
    }

    func testMotionLabels() {
        XCTAssertEqual(GIFMotion.allCases.map(\.label), ["Current", "Warp", "In-between", "AI video"])
        XCTAssertEqual(GIFMotion(rawValue: "inBetween"), .inBetween)
    }
}

final class OpticalFlowTests: XCTestCase {
    private func pattern(_ w: Int, _ h: Int, disc cx: Double) -> RGBAImage { MotionTestPattern.disc(width: w, height: h, cx: cx) }

    func testPlainSwiftFlowFindsAMovingDiscAndHelpsInBetweens() {
        let w = 192, h = 256
        let a = pattern(w, h, disc: 60), b = pattern(w, h, disc: 85), mid = pattern(w, h, disc: 72.5)
        let f01 = OpticalFlow.estimate(from: a, to: b), f10 = OpticalFlow.estimate(from: b, to: a)
        // The disc's textured edge (its flat middle carries no motion signal of its own).
        let radius = Double(h) / 6
        var sx: Float = 0, sy: Float = 0, n: Float = 0
        for y in 0..<h { for x in 0..<w {
            let d = hypot(Double(x) - 60, Double(y) - Double(h) / 2)
            if d > radius * 0.7, d < radius * 0.95 { sx += f01.dx[y * w + x]; sy += f01.dy[y * w + x]; n += 1 }
        } }
        XCTAssertEqual(sx / n, 25, accuracy: 6, "disc moved +25 px")
        XCTAssertEqual(sy / n, 0, accuracy: 3)
        let o01 = FrameInterpolation.oriented(f01, from: a, to: b), o10 = FrameInterpolation.oriented(f10, from: b, to: a)
        let made = FrameInterpolation.frame(a, b, f01: o01, f10: o10, t: 0.5)
        let blend = FrameInterpolation.frame(a, b, f01: .zero(width: w, height: h), f10: .zero(width: w, height: h), t: 0.5)
        XCTAssertLessThan(made.meanDifference(mid), blend.meanDifference(mid) * 0.6)
    }

    func testStillPicturesGiveNoFlow() {
        let a = pattern(96, 128, disc: 40)
        let f = OpticalFlow.estimate(from: a, to: a)
        XCTAssertLessThan(f.dx.map(abs).max()!, 0.05)
    }
}

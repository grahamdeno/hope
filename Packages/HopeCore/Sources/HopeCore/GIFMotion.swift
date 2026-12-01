import Foundation

/// How a GIF moves (his request, build 19): today's GIFs are a few separately drawn stills that
/// swap, which looks like a see-through overlay. Three other ways are offered side by side:
/// - `warp`: one picture, parts of it moved smoothly by a displacement field (drip, sway, breathe,
///   shimmer). Nothing is redrawn, so it can't pop, and it loops seamlessly.
/// - `inBetween`: the same keyframes as today, with frames filled in along the optical flow between
///   them, so each change is gradual.
/// - `aiVideo`: an optional on-device video model (downloaded only when he asks for it).
public enum GIFMotion: String, CaseIterable, Codable, Sendable {
    case current, warp, inBetween, aiVideo

    public var label: String {
        switch self {
        case .current: "Current"
        case .warp: "Warp"
        case .inBetween: "In-between"
        case .aiVideo: "AI video"
        }
    }

    public var explanation: String {
        switch self {
        case .current: "A few separately drawn frames that swap. Jumpy, but every frame is new."
        case .warp: "One picture, parts of it moved smoothly. Real-looking flow, nothing pops."
        case .inBetween: "The same frames, with in-between frames along the motion so changes are gradual."
        case .aiVideo: "A video model draws the motion. Needs a separate download."
        }
    }

    /// Settings key for the chosen motion (GIF maker and chat GIFs).
    public static let defaultsKey = "gifMotion"
    public static let warpPresetKey = "gifWarpPreset"
}

/// An 8-bit RGBA picture in memory, row-major, 4 bytes a pixel.
public struct RGBAImage: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4, "RGBA size mismatch")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(width: Int, height: Int, fill: (Int, Int) -> (UInt8, UInt8, UInt8)) {
        var data = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = fill(x, y)
                let i = (y * width + x) * 4
                data[i] = r; data[i + 1] = g; data[i + 2] = b
            }
        }
        self.init(width: width, height: height, pixels: data)
    }

    /// Luma 0...1 per pixel.
    public func luma() -> [Float] {
        var out = [Float](repeating: 0, count: width * height)
        pixels.withUnsafeBufferPointer { p in
            for i in 0..<(width * height) {
                out[i] = (0.299 * Float(p[i * 4]) + 0.587 * Float(p[i * 4 + 1]) + 0.114 * Float(p[i * 4 + 2])) / 255
            }
        }
        return out
    }

    /// Mean absolute difference per channel (0...255), for tests and choosing a flow direction.
    public func meanDifference(_ other: RGBAImage) -> Double {
        guard other.width == width, other.height == height else { return .infinity }
        var total = 0
        pixels.withUnsafeBufferPointer { a in
            other.pixels.withUnsafeBufferPointer { b in
                for i in stride(from: 0, to: a.count, by: 4) {
                    total += abs(Int(a[i]) - Int(b[i])) + abs(Int(a[i + 1]) - Int(b[i + 1])) + abs(Int(a[i + 2]) - Int(b[i + 2]))
                }
            }
        }
        return Double(total) / Double(width * height * 3)
    }

    /// Bilinear sample (clamped at the edges), written into `out` at `o`.
    @inline(__always)
    static func sample(_ p: UnsafeBufferPointer<UInt8>, _ w: Int, _ h: Int, _ x: Float, _ y: Float, into rgb: inout (Float, Float, Float)) {
        let cx = min(max(x, 0), Float(w - 1)), cy = min(max(y, 0), Float(h - 1))
        let x0 = Int(cx), y0 = Int(cy)
        let x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
        let fx = cx - Float(x0), fy = cy - Float(y0)
        let i00 = (y0 * w + x0) * 4, i10 = (y0 * w + x1) * 4, i01 = (y1 * w + x0) * 4, i11 = (y1 * w + x1) * 4
        let w00 = (1 - fx) * (1 - fy), w10 = fx * (1 - fy), w01 = (1 - fx) * fy, w11 = fx * fy
        rgb.0 = Float(p[i00]) * w00 + Float(p[i10]) * w10 + Float(p[i01]) * w01 + Float(p[i11]) * w11
        rgb.1 = Float(p[i00 + 1]) * w00 + Float(p[i10 + 1]) * w10 + Float(p[i01 + 1]) * w01 + Float(p[i11 + 1]) * w11
        rgb.2 = Float(p[i00 + 2]) * w00 + Float(p[i10 + 2]) * w10 + Float(p[i01 + 2]) * w01 + Float(p[i11 + 2]) * w11
    }

    @inline(__always)
    static func clampByte(_ v: Float) -> UInt8 { UInt8(min(max(v + 0.5, 0), 255)) }
}

/// A per-pixel displacement in pixels (dx, dy), at its own size.
public struct FlowField: Sendable {
    public var width: Int
    public var height: Int
    public var dx: [Float]
    public var dy: [Float]

    public init(width: Int, height: Int, dx: [Float], dy: [Float]) {
        precondition(dx.count == width * height && dy.count == width * height, "flow size mismatch")
        self.width = width
        self.height = height
        self.dx = dx
        self.dy = dy
    }

    public static func zero(width: Int, height: Int) -> FlowField {
        FlowField(width: width, height: height, dx: .init(repeating: 0, count: width * height), dy: .init(repeating: 0, count: width * height))
    }

    public func negated() -> FlowField {
        FlowField(width: width, height: height, dx: dx.map { -$0 }, dy: dy.map { -$0 })
    }

    /// Resampled to another size, vectors scaled with it (Vision may return a smaller field).
    public func resized(width w: Int, height h: Int) -> FlowField {
        guard w != width || h != height else { return self }
        let sx = Float(width) / Float(w), sy = Float(height) / Float(h)
        var ndx = [Float](repeating: 0, count: w * h), ndy = ndx
        for y in 0..<h {
            for x in 0..<w {
                let fx = min(max((Float(x) + 0.5) * sx - 0.5, 0), Float(width - 1))
                let fy = min(max((Float(y) + 0.5) * sy - 0.5, 0), Float(height - 1))
                let (a, b) = bilinear(fx, fy)
                ndx[y * w + x] = a / sx
                ndy[y * w + x] = b / sy
            }
        }
        return FlowField(width: w, height: h, dx: ndx, dy: ndy)
    }

    @inline(__always)
    public func bilinear(_ x: Float, _ y: Float) -> (Float, Float) {
        let cx = min(max(x, 0), Float(width - 1)), cy = min(max(y, 0), Float(height - 1))
        let x0 = Int(cx), y0 = Int(cy)
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let fx = cx - Float(x0), fy = cy - Float(y0)
        let i00 = y0 * width + x0, i10 = y0 * width + x1, i01 = y1 * width + x0, i11 = y1 * width + x1
        let a = dx[i00] * (1 - fx) * (1 - fy) + dx[i10] * fx * (1 - fy) + dx[i01] * (1 - fx) * fy + dx[i11] * fx * fy
        let b = dy[i00] * (1 - fx) * (1 - fy) + dy[i10] * fx * (1 - fy) + dy[i01] * (1 - fx) * fy + dy[i11] * fx * fy
        return (a, b)
    }
}

/// Smooth value noise, deterministic (no randomness between runs), for organic motion fields.
enum SmoothNoise {
    @inline(__always)
    static func hash(_ x: Int, _ y: Int, _ seed: UInt32) -> Float {
        var h = UInt32(truncatingIfNeeded: x &* 374761393) &+ UInt32(truncatingIfNeeded: y &* 668265263) &+ seed &* 2246822519
        h = (h ^ (h >> 13)) &* 1274126177
        h ^= h >> 16
        return Float(h & 0xFFFF) / 65535
    }

    /// 0...1 at a point, `scale` pixels per cell.
    static func value(_ x: Float, _ y: Float, scale: Float, seed: UInt32) -> Float {
        let fx = x / scale, fy = y / scale
        let x0 = Int(floor(fx)), y0 = Int(floor(fy))
        let tx = fx - Float(x0), ty = fy - Float(y0)
        let sx = tx * tx * (3 - 2 * tx), sy = ty * ty * (3 - 2 * ty)
        let a = hash(x0, y0, seed), b = hash(x0 + 1, y0, seed), c = hash(x0, y0 + 1, seed), d = hash(x0 + 1, y0 + 1, seed)
        return (a * (1 - sx) + b * sx) * (1 - sy) + (c * (1 - sx) + d * sx) * sy
    }
}

/// Mode 1: one picture, warped smoothly over a seamless loop.
public enum MotionWarp {
    public enum Preset: String, CaseIterable, Codable, Sendable {
        case drip, sway, breathe, shimmer

        public var label: String {
            switch self {
            case .drip: "Drip / flow down"
            case .sway: "Sway"
            case .breathe: "Breathe"
            case .shimmer: "Shimmer"
            }
        }

        /// What moves when he hasn't painted anything.
        public var defaultArea: String {
            switch self {
            case .drip: "the bright, glossy parts"
            case .sway: "the upper part, more toward the top"
            case .breathe: "the middle, softly"
            case .shimmer: "everything, very lightly"
            }
        }
    }

    public struct Settings: Sendable {
        public var preset: Preset
        /// 0...1, scales how far things move.
        public var strength: Float
        public var frames: Int
        /// Optional 0...1 per pixel (picture size): where it moves. Nil uses the preset's default area.
        public var mask: [Float]?

        public init(preset: Preset, strength: Float = 0.6, frames: Int = 24, mask: [Float]? = nil) {
            self.preset = preset
            self.strength = strength
            self.frames = frames
            self.mask = mask
        }
    }

    /// Seconds per frame for warp GIFs (about 14 fps; 24 frames loop in about 1.7 s).
    public static let frameDelay = 0.07

    /// The loop's frames. `progress` gets 0...1 and returns false to stop (cancel); a stopped run
    /// returns the frames made so far.
    public static func frames(of image: RGBAImage, settings: Settings, progress: (Double) -> Bool = { _ in true }) -> [RGBAImage] {
        let w = image.width, h = image.height
        let n = max(2, settings.frames)
        let mask = settings.mask.map { blurred($0, width: w, height: h, radius: max(2, min(w, h) / 80)) } ?? defaultMask(settings.preset, image: image)
        let strength = min(max(settings.strength, 0), 1)
        let unit = Float(min(w, h)) // amplitudes are fractions of the short side
        var out: [RGBAImage] = []
        out.reserveCapacity(n)

        switch settings.preset {
        case .drip:
            // Flow-map loop: two copies of the picture slide down along the field, half a period
            // apart, each fading out at the moment it jumps back, so the motion is continuous.
            let travel = unit * (0.012 + 0.03 * strength)
            var speed = [Float](repeating: 0, count: w * h)
            var drift = [Float](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    let streak = 0.55 + 0.45 * SmoothNoise.value(Float(x), Float(y) * 0.25, scale: unit * 0.03, seed: 7)
                    speed[i] = mask[i] * streak
                    drift[i] = mask[i] * (SmoothNoise.value(Float(x), Float(y), scale: unit * 0.12, seed: 11) - 0.5) * 0.25
                }
            }
            for f in 0..<n {
                let (a, b, wa) = dripLayers(t: Float(f) / Float(n), travel: travel)
                out.append(render(image) { i, x, y in
                    let s = speed[i], d = drift[i]
                    return ((x - d * a, y - s * a), (x - d * b, y - s * b), wa)
                })
                if !progress(Double(f + 1) / Double(n)) { return out }
            }
        case .sway:
            let amp = unit * (0.004 + 0.012 * strength)
            var phase = [Float](repeating: 0, count: w * h)
            var weight = [Float](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    phase[i] = SmoothNoise.value(Float(x), Float(y), scale: unit * 0.35, seed: 3) * 1.6
                    weight[i] = mask[i]
                }
            }
            for f in 0..<n {
                let t = Float(f) / Float(n) * 2 * .pi
                out.append(render(image) { i, x, y in
                    let wgt = weight[i] * amp
                    let dx = wgt * sin(t + phase[i]), dy = wgt * 0.25 * sin(2 * t + phase[i])
                    return ((x - dx, y - dy), (x, y), 1)
                })
                if !progress(Double(f + 1) / Double(n)) { return out }
            }
        case .breathe:
            let amount = 0.006 + 0.016 * strength
            let cx = Float(w) * 0.5, cy = Float(h) * 0.55
            for f in 0..<n {
                let s = amount * (0.5 - 0.5 * cos(Float(f) / Float(n) * 2 * .pi))
                out.append(render(image) { i, x, y in
                    let k = s * mask[i]
                    return ((cx + (x - cx) * (1 - k), cy + (y - cy) * (1 - k)), (x, y), 1)
                })
                if !progress(Double(f + 1) / Double(n)) { return out }
            }
        case .shimmer:
            let amp = unit * (0.0015 + 0.005 * strength)
            var phase = [Float](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    phase[y * w + x] = SmoothNoise.value(Float(x), Float(y), scale: unit * 0.05, seed: 5) * 2 * .pi * 2
                }
            }
            for f in 0..<n {
                let t = Float(f) / Float(n) * 2 * .pi
                out.append(render(image) { i, x, y in
                    let a = amp * mask[i]
                    return ((x + a * cos(t + phase[i]), y + a * sin(t + phase[i])), (x, y), 1)
                })
                if !progress(Double(f + 1) / Double(n)) { return out }
            }
        }
        return out
    }

    /// The two drip layers at loop time t: how far each has slid down, and layer A's weight.
    /// A layer's weight is 0 exactly when it jumps back to the start, so the jump is never seen.
    static func dripLayers(t: Float, travel: Float) -> (a: Float, b: Float, weightA: Float) {
        let pa = t - floor(t), pb = (t + 0.5) - floor(t + 0.5)
        return ((pa - 0.5) * travel, (pb - 0.5) * travel, 1 - abs(2 * pa - 1))
    }

    /// Each output pixel is two samples of the source mixed: (pointA, pointB, weight of A).
    static func render(_ image: RGBAImage, _ map: (Int, Float, Float) -> ((Float, Float), (Float, Float), Float)) -> RGBAImage {
        let w = image.width, h = image.height
        var out = [UInt8](repeating: 255, count: w * h * 4)
        image.pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                var a = (Float(0), Float(0), Float(0)), b = a
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * w + x
                        let (pa, pb, wa) = map(i, Float(x), Float(y))
                        RGBAImage.sample(src, w, h, pa.0, pa.1, into: &a)
                        if wa < 1 {
                            RGBAImage.sample(src, w, h, pb.0, pb.1, into: &b)
                            let wb = 1 - wa
                            a = (a.0 * wa + b.0 * wb, a.1 * wa + b.1 * wb, a.2 * wa + b.2 * wb)
                        }
                        dst[i * 4] = RGBAImage.clampByte(a.0)
                        dst[i * 4 + 1] = RGBAImage.clampByte(a.1)
                        dst[i * 4 + 2] = RGBAImage.clampByte(a.2)
                    }
                }
            }
        }
        return RGBAImage(width: w, height: h, pixels: out)
    }

    /// Where each preset moves when nothing is painted.
    public static func defaultMask(_ preset: Preset, image: RGBAImage) -> [Float] {
        let w = image.width, h = image.height
        var mask = [Float](repeating: 0, count: w * h)
        switch preset {
        case .drip:
            // Bright, glossy areas (liquid catches the light), softened.
            let luma = image.luma()
            for i in 0..<(w * h) {
                let t = min(max((luma[i] - 0.55) / 0.35, 0), 1)
                mask[i] = t * t * (3 - 2 * t)
            }
            mask = blurred(mask, width: w, height: h, radius: max(2, min(w, h) / 60))
        case .sway:
            for y in 0..<h {
                let v = 1 - Float(y) / Float(max(1, h - 1))
                for x in 0..<w { mask[y * w + x] = v * v }
            }
        case .breathe:
            let cx = Float(w) * 0.5, cy = Float(h) * 0.55, r = Float(min(w, h)) * 0.55
            for y in 0..<h {
                for x in 0..<w {
                    let d = hypot(Float(x) - cx, Float(y) - cy) / r
                    let t = max(0, 1 - d)
                    mask[y * w + x] = t * t * (3 - 2 * t)
                }
            }
        case .shimmer:
            for i in 0..<(w * h) { mask[i] = 1 }
        }
        return mask
    }

    /// Separable box blur, applied twice (close to a gaussian), for soft mask edges.
    public static func blurred(_ values: [Float], width w: Int, height h: Int, radius: Int) -> [Float] {
        guard radius > 0, values.count == w * h else { return values }
        var a = values, b = values
        for _ in 0..<2 {
            for y in 0..<h {
                var sum: Float = 0
                let row = y * w
                for x in -radius...radius { sum += a[row + min(max(x, 0), w - 1)] }
                for x in 0..<w {
                    b[row + x] = sum / Float(2 * radius + 1)
                    sum += a[row + min(x + radius + 1, w - 1)] - a[row + max(x - radius, 0)]
                }
            }
            for x in 0..<w {
                var sum: Float = 0
                for y in -radius...radius { sum += b[min(max(y, 0), h - 1) * w + x] }
                for y in 0..<h {
                    a[y * w + x] = sum / Float(2 * radius + 1)
                    sum += b[min(y + radius + 1, h - 1) * w + x] - b[max(y - radius, 0) * w + x]
                }
            }
        }
        return a
    }
}

/// Mode 2: frames filled in between keyframes along their optical flow.
public enum FrameInterpolation {
    /// In-between frames per pair of keyframes.
    public static let defaultInBetweens = 5

    /// A frame at time t (0 = a, 1 = b). `f01` moves a pixel of `a` to where it is in `b`
    /// (b(p + f01(p)) ≈ a(p)); `f10` the other way. Each keyframe's flow is projected forward to
    /// time t (splatted, the more reliable pixels winning where things overlap), holes are filled
    /// from their neighbours, and both keyframes are warped there and mixed. Where only one keyframe
    /// lands (something appears or is hidden) the frame leans on that one.
    public static func frame(_ a: RGBAImage, _ b: RGBAImage, f01: FlowField, f10: FlowField, t: Float) -> RGBAImage {
        let w = a.width, h = a.height
        precondition(b.width == w && b.height == h && f01.width == w && f10.width == w && f01.height == h && f10.height == h, "sizes must match")
        if t <= 0 { return a }
        if t >= 1 { return b }
        let (ta, ca) = project(f01, back: f10, t: t)
        let (tb, cb) = project(f10, back: f01, t: 1 - t)
        var out = [UInt8](repeating: 255, count: w * h * 4)
        a.pixels.withUnsafeBufferPointer { pa in
            b.pixels.withUnsafeBufferPointer { pb in
                out.withUnsafeMutableBufferPointer { dst in
                    var colA = (Float(0), Float(0), Float(0)), colB = colA
                    for y in 0..<h {
                        for x in 0..<w {
                            let i = y * w + x
                            let fx = Float(x), fy = Float(y)
                            RGBAImage.sample(pa, w, h, fx + ta.dx[i], fy + ta.dy[i], into: &colA)
                            RGBAImage.sample(pb, w, h, fx + tb.dx[i], fy + tb.dy[i], into: &colB)
                            var wa = (1 - t) * (0.02 + ca[i])
                            var wb = t * (0.02 + cb[i])
                            let sum = wa + wb
                            wa /= sum; wb /= sum
                            dst[i * 4] = RGBAImage.clampByte(colA.0 * wa + colB.0 * wb)
                            dst[i * 4 + 1] = RGBAImage.clampByte(colA.1 * wa + colB.1 * wb)
                            dst[i * 4 + 2] = RGBAImage.clampByte(colA.2 * wa + colB.2 * wb)
                        }
                    }
                }
            }
        }
        return RGBAImage(width: w, height: h, pixels: out)
    }

    /// The flow from time t back to the keyframe that `forward` starts from, plus how well each
    /// pixel is covered (0...1). Pixels whose forward and backward flows disagree (likely hidden in
    /// the other frame) count for little.
    static func project(_ forward: FlowField, back: FlowField, t: Float) -> (FlowField, [Float]) {
        let w = forward.width, h = forward.height
        var sx = [Float](repeating: 0, count: w * h), sy = sx, sw = sx, cw = sx
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let u = forward.dx[i], v = forward.dy[i]
                let (bu, bv) = back.bilinear(Float(x) + u, Float(y) + v)
                let err = hypot(u + bu, v + bv)
                // Reliable pixels count more, and where two land on the same spot the one that moves
                // more (usually in front) wins.
                let trust = exp(min(hypot(u, v) * 0.35, 30)) / (1 + err * err)
                let qx = Float(x) + t * u, qy = Float(y) + t * v
                let x0 = Int(floor(qx)), y0 = Int(floor(qy))
                let fx = qx - Float(x0), fy = qy - Float(y0)
                for (ox, oy, wt) in [(0, 0, (1 - fx) * (1 - fy)), (1, 0, fx * (1 - fy)), (0, 1, (1 - fx) * fy), (1, 1, fx * fy)] {
                    let tx = x0 + ox, ty = y0 + oy
                    guard tx >= 0, ty >= 0, tx < w, ty < h, wt > 1e-4 else { continue }
                    let j = ty * w + tx
                    let k = wt * trust
                    sx[j] += -t * u * k
                    sy[j] += -t * v * k
                    sw[j] += k
                    cw[j] += wt
                }
            }
        }
        var dx = [Float](repeating: 0, count: w * h), dy = dx, cover = dx
        var known = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) where sw[i] > 1e-3 {
            dx[i] = sx[i] / sw[i]; dy[i] = sy[i] / sw[i]
            cover[i] = min(1, cw[i])
            known[i] = true
        }
        // Fill holes from known neighbours, growing inward a ring at a time.
        var remaining = known.filter { !$0 }.count
        var pass = 0
        while remaining > 0 && pass < max(w, h) {
            pass += 1
            var next = known
            var ndx = dx, ndy = dy
            var filled = 0
            for y in 0..<h {
                for x in 0..<w where !known[y * w + x] {
                    var ax: Float = 0, ay: Float = 0, n: Float = 0
                    for (ox, oy) in [(-1, 0), (1, 0), (0, -1), (0, 1), (-1, -1), (1, 1), (-1, 1), (1, -1)] {
                        let nx = x + ox, ny = y + oy
                        guard nx >= 0, ny >= 0, nx < w, ny < h, known[ny * w + nx] else { continue }
                        ax += dx[ny * w + nx]; ay += dy[ny * w + nx]; n += 1
                    }
                    if n > 0 {
                        let i = y * w + x
                        ndx[i] = ax / n; ndy[i] = ay / n
                        next[i] = true
                        filled += 1
                    }
                }
            }
            if filled == 0 { break }
            known = next; dx = ndx; dy = ndy
            remaining -= filled
        }
        return (FlowField(width: w, height: h, dx: dx, dy: dy), cover)
    }

    /// `a` rebuilt by sampling `b` along `flow` (a(p) ≈ b(p + flow(p))).
    public static func backwardWarp(_ b: RGBAImage, flow: FlowField) -> RGBAImage {
        MotionWarp.render(b) { i, x, y in ((x + flow.dx[i], y + flow.dy[i]), (x, y), 1) }
    }

    /// Optical flow providers differ in sign convention; this returns the flow that best maps
    /// a onto b in our convention (b(p + f(p)) ≈ a(p)), trying it as given and negated.
    public static func oriented(_ flow: FlowField, from a: RGBAImage, to b: RGBAImage) -> FlowField {
        let neg = flow.negated()
        let asIs = backwardWarp(b, flow: flow).meanDifference(a)
        let flipped = backwardWarp(b, flow: neg).meanDifference(a)
        return flipped < asIs ? neg : flow
    }

    /// Keyframes plus in-betweens. `loop` also fills between the last and the first. `flows`
    /// returns (f01, f10) for each pair, or nil to fall back to a plain blend for that pair.
    /// `progress` returns false to stop.
    public static func sequence(_ keys: [RGBAImage], inBetweens: Int = defaultInBetweens, loop: Bool,
                                flows: (RGBAImage, RGBAImage) -> (FlowField, FlowField)?,
                                progress: (Double) -> Bool = { _ in true }) -> [RGBAImage] {
        guard keys.count >= 2 else { return keys }
        let pairs = loop ? keys.count : keys.count - 1
        var out: [RGBAImage] = []
        for p in 0..<pairs {
            let a = keys[p], b = keys[(p + 1) % keys.count]
            out.append(a)
            let pair = flows(a, b)
            let zero = FlowField.zero(width: a.width, height: a.height)
            for k in 1...max(1, inBetweens) where inBetweens > 0 {
                let t = Float(k) / Float(inBetweens + 1)
                out.append(frame(a, b, f01: pair?.0 ?? zero, f10: pair?.1 ?? zero, t: t))
            }
            if !progress(Double(p + 1) / Double(pairs)) { return out }
        }
        if !loop, let last = keys.last { out.append(last) }
        return out
    }

    /// Seconds per frame so the whole GIF keeps the pace he chose for the keyframes.
    public static func delay(keyDelay: Double, inBetweens: Int) -> Double {
        max(0.02, keyDelay / Double(max(0, inBetweens) + 1))
    }
}

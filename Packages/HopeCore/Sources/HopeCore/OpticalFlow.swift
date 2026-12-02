import Foundation

/// Dense optical flow in plain Swift (pyramidal Lucas–Kanade on luma), used when Vision can't
/// measure motion (some phones/Macs refuse VNGenerateOpticalFlowRequest). The flow says where each
/// pixel of `a` is found in `b`: a(x, y) ≈ b(x + dx, y + dy).
public enum OpticalFlow {
    struct Plane {
        var w: Int, h: Int, v: [Float]
        @inline(__always) func at(_ x: Int, _ y: Int) -> Float { v[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)] }
        @inline(__always) func sample(_ x: Float, _ y: Float) -> Float {
            let cx = min(max(x, 0), Float(w - 1)), cy = min(max(y, 0), Float(h - 1))
            let x0 = Int(cx), y0 = Int(cy), x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
            let fx = cx - Float(x0), fy = cy - Float(y0)
            let top = v[y0 * w + x0] * (1 - fx) + v[y0 * w + x1] * fx
            let bottom = v[y1 * w + x0] * (1 - fx) + v[y1 * w + x1] * fx
            return top * (1 - fy) + bottom * fy
        }
        func half() -> Plane {
            let nw = max(1, w / 2), nh = max(1, h / 2)
            var out = [Float](repeating: 0, count: nw * nh)
            for y in 0..<nh {
                for x in 0..<nw {
                    out[y * nw + x] = (at(2 * x, 2 * y) + at(2 * x + 1, 2 * y) + at(2 * x, 2 * y + 1) + at(2 * x + 1, 2 * y + 1)) / 4
                }
            }
            return Plane(w: nw, h: nh, v: out)
        }
    }

    /// Sum over a (2r+1)² window at every pixel (edges clamped), via an integral image.
    static func boxSum(_ v: [Float], _ w: Int, _ h: Int, radius r: Int) -> [Float] {
        var integral = [Double](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            var row = 0.0
            for x in 0..<w {
                row += Double(v[y * w + x])
                integral[(y + 1) * (w + 1) + x + 1] = integral[y * (w + 1) + x + 1] + row
            }
        }
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let y0 = max(0, y - r), y1 = min(h, y + r + 1)
            for x in 0..<w {
                let x0 = max(0, x - r), x1 = min(w, x + r + 1)
                let s = integral[y1 * (w + 1) + x1] - integral[y0 * (w + 1) + x1] - integral[y1 * (w + 1) + x0] + integral[y0 * (w + 1) + x0]
                out[y * w + x] = Float(s)
            }
        }
        return out
    }

    public static func estimate(from a: RGBAImage, to b: RGBAImage, levels: Int = 5, iterations: Int = 5, radius: Int = 3) -> FlowField {
        precondition(a.width == b.width && a.height == b.height, "flow needs same-size pictures")
        var pa = [Plane(w: a.width, h: a.height, v: a.luma())]
        var pb = [Plane(w: b.width, h: b.height, v: b.luma())]
        while pa.count < levels, min(pa.last!.w, pa.last!.h) >= 32 {
            pa.append(pa.last!.half()); pb.append(pb.last!.half())
        }
        var u = [Float](repeating: 0, count: pa.last!.w * pa.last!.h), v = u
        var uw = pa.last!.w, uh = pa.last!.h
        for level in stride(from: pa.count - 1, through: 0, by: -1) {
            let A = pa[level], B = pb[level], w = A.w, h = A.h
            if uw != w || uh != h {
                // Upsample the coarser flow (vectors double).
                let sx = Float(uw) / Float(w), sy = Float(uh) / Float(h)
                let coarse = FlowField(width: uw, height: uh, dx: u, dy: v)
                var nu = [Float](repeating: 0, count: w * h), nv = nu
                for y in 0..<h {
                    for x in 0..<w {
                        let (cu, cv) = coarse.bilinear((Float(x) + 0.5) * sx - 0.5, (Float(y) + 0.5) * sy - 0.5)
                        nu[y * w + x] = cu / sx; nv[y * w + x] = cv / sy
                    }
                }
                u = nu; v = nv; uw = w; uh = h
            }
            var ax = [Float](repeating: 0, count: w * h), ay = ax
            for y in 0..<h {
                for x in 0..<w {
                    ax[y * w + x] = (A.at(x + 1, y) - A.at(x - 1, y)) / 2
                    ay[y * w + x] = (A.at(x, y + 1) - A.at(x, y - 1)) / 2
                }
            }
            for _ in 0..<iterations {
                var ixx = [Float](repeating: 0, count: w * h), ixy = ixx, iyy = ixx, ixt = ixx, iyt = ixx
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * w + x
                        let fx = Float(x) + u[i], fy = Float(y) + v[i]
                        let bw = B.sample(fx, fy)
                        let gx = (ax[i] + (B.sample(fx + 1, fy) - B.sample(fx - 1, fy)) / 2) / 2
                        let gy = (ay[i] + (B.sample(fx, fy + 1) - B.sample(fx, fy - 1)) / 2) / 2
                        let it = bw - A.v[i]
                        ixx[i] = gx * gx; ixy[i] = gx * gy; iyy[i] = gy * gy; ixt[i] = gx * it; iyt[i] = gy * it
                    }
                }
                let sxx = boxSum(ixx, w, h, radius: radius), sxy = boxSum(ixy, w, h, radius: radius), syy = boxSum(iyy, w, h, radius: radius)
                let sxt = boxSum(ixt, w, h, radius: radius), syt = boxSum(iyt, w, h, radius: radius)
                let n = Float((2 * radius + 1) * (2 * radius + 1))
                for i in 0..<(w * h) {
                    let reg: Float = 1e-4 * n
                    let a11 = sxx[i] + reg, a12 = sxy[i], a22 = syy[i] + reg
                    let det = a11 * a22 - a12 * a12
                    guard det > 1e-12 else { continue }
                    var du = -(a22 * sxt[i] - a12 * syt[i]) / det
                    var dv = -(a11 * syt[i] - a12 * sxt[i]) / det
                    du = min(max(du, -2), 2); dv = min(max(dv, -2), 2)
                    u[i] += du; v[i] += dv
                }
            }
            // A light smoothing keeps the field coherent in flat areas.
            let su = boxSum(u, w, h, radius: 1), sv = boxSum(v, w, h, radius: 1)
            u = su.map { $0 / 9 }; v = sv.map { $0 / 9 }
        }
        return FlowField(width: a.width, height: a.height, dx: u, dy: v)
    }
}

/// A neutral test picture for the motion tests and bench (no people): an irregular textured
/// background with a bright disc centred at `cx`.
public enum MotionTestPattern {
    public static func disc(width w: Int, height h: Int, cx: Double) -> RGBAImage {
        RGBAImage(width: w, height: h) { x, y in
            let px = Double(x), py = Double(y), half = Double(h) / 2
            if hypot(px - cx, py - half) < Double(h) / 6 { return (235, 190, 60) }
            let fine = SmoothNoise.value(Float(x), Float(y), scale: 5, seed: 3)
            let coarse = SmoothNoise.value(Float(x), Float(y), scale: 17, seed: 9)
            let v = 40 + 90 * Double(0.5 * fine + 0.5 * coarse)
            return (UInt8(v), UInt8(v + 15), UInt8(v + 40))
        }
    }
}

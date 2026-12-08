import Foundation

/// The face detail pass (Graham's go, 2026-12-04): after a photo is drawn, the face is cropped out,
/// enlarged to the picture's own size, redrawn with image-to-image at low strength by the model that
/// is still loaded, and pasted back with a feathered edge. It adds a few steps, never another model.
/// Pure geometry here, so it's tested on Linux. Rects are in pixels with the origin at the top left.
public enum FaceDetail {
    /// Image-to-image strength of the redraw: low enough to keep the face, pose and colours, high
    /// enough to redraw eyes and features at full resolution.
    public static let strength: Float = 0.35
    /// Her character model's face redraw: strong enough to bring back her trained face where she was drawn
    /// small (full-body and wide shots drifted to a different, generic face; his tests, 2026-12-08). The
    /// enlarged crop gives the model a big face to draw, where its training of her holds.
    public static let characterFaceStrength: Float = 0.5

    /// The strength for one detail pass.
    public static func strength(face: Bool, character: Bool) -> Float {
        face && character ? characterFaceStrength : strength
    }
    /// The crop is this many face sizes tall (or wide), so hair, ears and chin come along.
    public static let context: Double = 2.4
    /// The crop's centre sits this many face sizes above the face's centre (keeps the hair).
    public static let lift: Double = 0.1
    /// No pass when the crop would be at least this share of the picture's height: the face is
    /// already drawn large and the redraw would add little.
    public static let largestShare: Double = 0.6
    /// Faces smaller than this many pixels are likely a misdetection; no pass.
    public static let smallestFace: Double = 16

    /// About how many steps the redraw runs (`stepCount x strength` for image-to-image). For the log
    /// and the estimate only; progress uses the count the pipeline reports.
    public static func steps(stepCount: Int) -> Int {
        max(1, Int((Float(stepCount) * strength).rounded()))
    }

    /// The crop around `face` with the picture's own aspect ratio, kept inside the picture. Nil when
    /// the pass isn't worth it (face too large or too small, or a bad size).
    public static func crop(face: CGRect, width: Int, height: Int, context: Double = FaceDetail.context,
                            lift: Double = FaceDetail.lift) -> CGRect? {
        guard width > 0, height > 0, face.width.isFinite, face.height.isFinite else { return nil }
        let w = Double(width), h = Double(height)
        let size = Double(max(face.width, face.height))
        guard size >= smallestFace else { return nil }
        let aspect = w / h
        let need = size * context
        // Tall enough for the face and its context, and wide enough once shaped to the aspect.
        let cropH = max(need, need / aspect)
        guard cropH < h * largestShare else { return nil }
        let cropW = cropH * aspect
        let cx = Double(face.midX)
        let cy = Double(face.midY) - lift * size
        let x = min(max(0, cx - cropW / 2), w - cropW)
        let y = min(max(0, cy - cropH / 2), h - cropH)
        return CGRect(x: x.rounded(), y: y.rounded(), width: cropW.rounded(), height: cropH.rounded())
    }

    /// The face to redraw when several were found: the largest.
    public static func pick(_ faces: [CGRect]) -> CGRect? {
        faces.filter { $0.width > 0 && $0.height > 0 }.max { $0.width * $0.height < $1.width * $1.height }
    }

    /// A face box estimated from head points (nose, eyes, ears) when no face box was found. Nil with
    /// fewer than two points.
    public static func face(fromHeadPoints points: [CGPoint]) -> CGRect? {
        guard points.count >= 2 else { return nil }
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
        let spread = max(maxX - minX, maxY - minY)
        // Eyes to ears span a bit over half a face; nose and eyes sit near its middle.
        let size = spread * 1.8
        guard size > 0 else { return nil }
        let cx = xs.reduce(0, +) / CGFloat(xs.count)
        let cy = ys.reduce(0, +) / CGFloat(ys.count)
        return CGRect(x: cx - size / 2, y: cy - size / 2, width: size, height: size)
    }

    /// Hands: the crop is this many hand sizes across (fingers and wrist come along), centred.
    public static let handContext: Double = 2.2

    /// A hand box from its joint points (wrist, knuckles, fingertips): their bounds, grown a little
    /// because the joints sit inside the outline. Nil with fewer than four points.
    public static func hand(fromJoints points: [CGPoint]) -> CGRect? {
        guard points.count >= 4 else { return nil }
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
        let size = max(maxX - minX, maxY - minY) * 1.25
        guard size > 0 else { return nil }
        return CGRect(x: (minX + maxX) / 2 - size / 2, y: (minY + maxY) / 2 - size / 2, width: size, height: size)
    }

    /// The crop around a hand (same rules as a face, no lift).
    public static func crop(hand: CGRect, width: Int, height: Int) -> CGRect? {
        crop(face: hand, width: width, height: height, context: handContext, lift: 0)
    }
}

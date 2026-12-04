import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import HopeCore

/// The image work around the face detail pass (Graham's go, 2026-12-04): find the face, cut out
/// and enlarge its crop for the redraw, and paste the redrawn crop back with a feathered edge.
/// The redraw itself runs in `ImageEngine` with the model already loaded. The geometry is
/// `FaceDetail` in HopeCore.
enum FaceDetailPass {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    enum Target: String {
        case face, hand
    }

    struct Region {
        /// Pixels, origin at the top left, the picture's own aspect ratio.
        let crop: CGRect
        /// How the face was found, for the engine log.
        let found: String
    }

    static func region(_ target: Target, in image: CGImage) -> Region? {
        switch target {
        case .face: region(in: image)
        case .hand: handRegion(in: image)
        }
    }

    /// The largest hand's crop, from Vision's hand pose, or nil when none was found (or it's large).
    static func handRegion(in image: CGImage) -> Region? {
        let width = image.width, height = image.height
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let boxes = (request.results ?? []).compactMap { hand -> CGRect? in
            guard let points = try? hand.recognizedPoints(.all) else { return nil }
            let joints = points.values.filter { $0.confidence > 0.3 }.map {
                CGPoint(x: $0.location.x * CGFloat(width), y: (1 - $0.location.y) * CGFloat(height))
            }
            return FaceDetail.hand(fromJoints: joints)
        }
        guard let hand = FaceDetail.pick(boxes) else { return nil }
        return FaceDetail.crop(hand: hand, width: width, height: height).map { Region(crop: $0, found: "hand pose") }
    }

    /// The crop to redraw, or nil when no face was found or the face is already drawn large.
    static func region(in image: CGImage) -> Region? {
        let width = image.width, height = image.height
        let handler = VNImageRequestHandler(cgImage: image)
        let faces = VNDetectFaceRectanglesRequest()
        let pose = VNDetectHumanBodyPoseRequest()
        try? handler.perform([faces, pose])

        let boxes = (faces.results ?? []).map { topLeft($0.boundingBox, width: width, height: height) }
        if let face = FaceDetail.pick(boxes) {
            return FaceDetail.crop(face: face, width: width, height: height).map { Region(crop: $0, found: "face box") }
        }
        // Illustrated faces often have no face box; the body pose's head points still land.
        let heads: [VNHumanBodyPoseObservation.JointName] = [.nose, .leftEye, .rightEye, .leftEar, .rightEar]
        var best: CGRect?
        for body in pose.results ?? [] {
            guard let points = try? body.recognizedPoints(.all) else { continue }
            let head = heads.compactMap { name -> CGPoint? in
                guard let p = points[name], p.confidence > 0.3 else { return nil }
                return CGPoint(x: p.location.x * CGFloat(width), y: (1 - p.location.y) * CGFloat(height))
            }
            if let face = FaceDetail.face(fromHeadPoints: head), face.width * face.height > (best.map { $0.width * $0.height } ?? 0) {
                best = face
            }
        }
        guard let best else { return nil }
        return FaceDetail.crop(face: best, width: width, height: height).map { Region(crop: $0, found: "head points") }
    }

    /// The crop, enlarged to the picture's own size: the starting image for the redraw.
    static func enlarged(_ image: CGImage, crop: CGRect) -> CGImage? {
        guard let cut = image.cropping(to: crop.integral) else { return nil }
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        canvas.interpolationQuality = .high
        canvas.draw(cut, in: CGRect(x: 0, y: 0, width: width, height: height))
        return canvas.makeImage()
    }

    /// The redrawn crop, scaled back down and blended over the picture: full strength around the
    /// face, fading to the original well inside the crop's edge so no seam shows.
    static func paste(_ redrawn: CGImage, into image: CGImage, crop: CGRect) -> CGImage? {
        let base = CIImage(cgImage: image)
        let extent = base.extent
        let height = extent.height
        // Core Image's origin is at the bottom left.
        let rect = CGRect(x: crop.minX, y: height - crop.maxY, width: crop.width, height: crop.height)
        let scaled = CIImage(cgImage: redrawn)
            .transformed(by: CGAffineTransform(scaleX: rect.width / CGFloat(redrawn.width), y: rect.height / CGFloat(redrawn.height)))
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
            .cropped(to: rect)
        let side = min(rect.width, rect.height)
        let mask = CIFilter.radialGradient()
        mask.center = CGPoint(x: rect.midX, y: rect.midY)
        mask.radius0 = Float(side * 0.3)
        mask.radius1 = Float(side * 0.48)
        mask.color0 = CIColor.white
        mask.color1 = CIColor.black
        let blend = CIFilter.blendWithMask()
        blend.inputImage = scaled
        blend.backgroundImage = base
        blend.maskImage = mask.outputImage?.cropped(to: extent)
        guard let output = blend.outputImage?.cropped(to: extent) else { return nil }
        return context.createCGImage(output, from: extent)
    }

    /// Vision's normalized box (origin bottom left) in pixels with the origin at the top left.
    private static func topLeft(_ box: CGRect, width: Int, height: Int) -> CGRect {
        CGRect(x: box.minX * CGFloat(width), y: (1 - box.maxY) * CGFloat(height),
               width: box.width * CGFloat(width), height: box.height * CGFloat(height))
    }
}

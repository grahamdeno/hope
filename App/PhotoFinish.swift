import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// A light finishing pass on every generated photo, all on the phone: faces found by Vision get a
/// gentle denoise and sharpen (a touch-up, not a learned face restorer), then the whole picture gets
/// a faint film grain so skin doesn't look airbrushed (realistic models only; illustrated pictures
/// get no grain). Off in Settings > Photos > "Face touch-up".
enum PhotoFinish {

    static func apply(_ image: CGImage, grain: Bool = true) -> CGImage {
        let input = CIImage(cgImage: image)
        let extent = input.extent
        var output = input

        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        for face in (request.results ?? []).prefix(4) {
            // Vision's box is normalized with the origin at the bottom left, like Core Image.
            let box = VNImageRectForNormalizedRect(face.boundingBox, Int(extent.width), Int(extent.height))
                .insetBy(dx: -0.15 * face.boundingBox.width * extent.width, dy: -0.15 * face.boundingBox.height * extent.height)
                .intersection(extent)
            guard !box.isEmpty else { continue }
            let denoise = CIFilter.noiseReduction()
            // Clamped first, so the filters near the box edge don't sample transparent pixels.
            denoise.inputImage = output.clampedToExtent().cropped(to: box)
            denoise.noiseLevel = 0.015
            denoise.sharpness = 0.5
            let sharpen = CIFilter.unsharpMask()
            sharpen.inputImage = denoise.outputImage
            sharpen.radius = 1.6
            sharpen.intensity = 0.45
            guard let touched = sharpen.outputImage?.cropped(to: box) else { continue }
            // Feathered edge so the touched region blends in.
            let radius = min(box.width, box.height) / 2
            let mask = CIFilter.radialGradient()
            mask.center = CGPoint(x: box.midX, y: box.midY)
            // The fade ends inside the box: past its edge the touched copy is empty, so a mask still above
            // zero there drew a hard rectangle (lines across her forehead and neck).
            mask.radius0 = Float(radius * 0.55)
            mask.radius1 = Float(radius * 0.95)
            mask.color0 = CIColor.white
            mask.color1 = CIColor.black
            let blend = CIFilter.blendWithMask()
            blend.inputImage = touched
            blend.backgroundImage = output
            blend.maskImage = mask.outputImage?.cropped(to: extent)
            if let blended = blend.outputImage?.cropped(to: extent) { output = blended }
        }

        // Faint monochrome grain, on realistic pictures only.
        if grain, let noise = CIFilter.randomGenerator().outputImage?.cropped(to: extent) {
            let mono = CIFilter.colorMatrix()
            mono.inputImage = noise
            mono.rVector = CIVector(x: 0, y: 0.04, z: 0, w: 0)
            mono.gVector = CIVector(x: 0, y: 0.04, z: 0, w: 0)
            mono.bVector = CIVector(x: 0, y: 0.04, z: 0, w: 0)
            mono.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            mono.biasVector = CIVector(x: -0.02, y: -0.02, z: -0.02, w: 0)
            let over = CIFilter.additionCompositing()
            over.inputImage = mono.outputImage
            over.backgroundImage = output
            if let grained = over.outputImage?.cropped(to: extent) { output = grained }
        }
        return CIRender.context.createCGImage(output, from: extent) ?? image
    }
}

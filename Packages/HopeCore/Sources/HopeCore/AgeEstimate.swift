import Foundation

/// The fast first look of the adult check (`AdultGate`): a small face age model (InsightFace's
/// genderage, about 1 MB, converted to Core ML) on the Neural Engine, run on each face Apple's
/// Vision finds. It needs no big model load. Only a clear answer is taken: every face reads well
/// above the floor (pass) or a face reads clearly under 18 (fail). Anything in between, no face
/// where one is expected, or no model on the phone goes to the vision model as before.
/// Downloaded once from his private `age-v1` release. Pure rules here, tested on Linux.
public enum AgeEstimate {
    public static let tag = "age-v1"
    public static let manifestAsset = "age.json"
    public static let package = "Age.mlpackage"
    public static let inputName = "face"
    public static let outputName = "attributes"
    /// Model input side, and the face crop: a square 1.5 times the face box's longer side, around its centre.
    public static let side = 96
    public static let cropScale = 1.5

    /// Every face must read at least this to pass without the vision model: the floor plus a margin
    /// for the small model's error.
    public static let fastPassAge = AdultGate.intimateFloor + 5
    /// Any face under this fails at once (the vision model isn't asked).
    public static let clearFailAge = 18

    public enum Decision: Equatable, Sendable { case pass, fail, unsure }

    /// The decision from the ages read on the faces found. `faceInFrame` false is a detail shot (no face
    /// expected): no face found there passes, the same as the vision check's "none".
    public static func decide(ages: [Int], faceInFrame: Bool) -> Decision {
        if ages.isEmpty { return faceInFrame ? .unsure : .pass }
        if ages.contains(where: { $0 < clearFailAge }) { return .fail }
        if ages.allSatisfy({ $0 >= fastPassAge }) { return .pass }
        return .unsure
    }

    /// The model's age output (years / 100) as whole years.
    public static func years(_ raw: Double) -> Int { Int((raw * 100).rounded()) }

    /// The crop for a face box (pixels, origin top left): a square around the box centre, 1.5 times its
    /// longer side. It may reach past the picture's edges (the caller pads with the edge pixels).
    public static func crop(faceX x: Double, y: Double, width w: Double, height h: Double) -> (x: Double, y: Double, side: Double) {
        let side = max(w, h) * cropScale
        return (x + w / 2 - side / 2, y + h / 2 - side / 2, side)
    }

    /// The release's list: the Core ML package's files, each with size and SHA-256.
    public struct Manifest: Codable, Sendable, Equatable {
        public let format: Int
        public let name: String
        public let side: Int
        public let files: [PrivateModelManifest.File]

        public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

        public var problems: [String] {
            var found: [String] = []
            if format != 1 { found.append("unknown format \(format)") }
            if side != AgeEstimate.side { found.append("input \(side) isn't what this build uses") }
            for file in files where file.path.hasPrefix("/") || file.path.split(separator: "/").contains("..") || file.path.isEmpty {
                found.append("bad path \(file.path)")
            }
            if !files.contains(where: { $0.path.hasPrefix(AgeEstimate.package + "/") }) { found.append("missing \(AgeEstimate.package)") }
            return found
        }
    }
}

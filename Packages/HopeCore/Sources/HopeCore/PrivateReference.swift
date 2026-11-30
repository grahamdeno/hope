import Foundation

/// A photo in the Face ID-locked "Intimate reference" set. Only its file name and one neutral tag
/// (a body part, "face" or "full body") are stored; the photo itself stays in Hope's protected folder.
public struct PrivateRef: Codable, Equatable, Sendable, Identifiable {
    public var fileName: String
    public var tag: String
    public var id: String { fileName }
    public init(fileName: String, tag: String) {
        self.fileName = fileName
        self.tag = tag
    }

    /// Tags offered when a photo is added: the neutral detail parts plus two framings.
    public static let tags = ["face", "full body"] + ImagePrompt.detailParts
    /// Image-to-image strength: high, so the request (pose, setting) wins and the photo only guides likeness.
    public static let strength: Float = 0.78

    /// The reference for this request, or nil. A reference is used only when the request calls for
    /// it: the body part he asked about matches a tag, or a close-up matches "face" or a full-body shot
    /// "full body". Several matches rotate by seed so photos vary.
    public static func pick(_ refs: [PrivateRef], request: String?, framing: ImagePrompt.Framing, extraParts: [String] = [],
                            seed: UInt32) -> PrivateRef? {
        guard !refs.isEmpty else { return nil }
        var wanted: String?
        if let request, let part = ImagePrompt.detailPart(request, extra: extraParts) {
            wanted = part
        } else if framing == .closeUp {
            wanted = "face"
        } else if framing == .fullBody, let request, request.lowercased().contains("full body") {
            wanted = "full body"
        }
        guard let wanted else { return nil }
        let singular = wanted.hasSuffix("s") ? String(wanted.dropLast()) : wanted
        let matches = refs.filter { ref in
            let tag = ref.tag.lowercased()
            return tag == wanted || tag == singular || tag + "s" == wanted
        }
        guard !matches.isEmpty else { return nil }
        return matches[Int(seed % UInt32(matches.count))]
    }
}

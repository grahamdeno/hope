import Foundation

/// The picture's shape. The photo models only draw the latent shape they were converted for, so each
/// non-square shape is its own UNet and VAE (a "shape pack", from the private hope-models release);
/// the text encoders are shared with the square model.
public enum ImageShape: String, Codable, Sendable, CaseIterable, Identifiable {
    case square, portrait, landscape

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .square: "Square"
        case .portrait: "Portrait"
        case .landscape: "Landscape"
        }
    }

    /// Pixel size for a model family: SDXL 1024 x 1024, 832 x 1216, 1216 x 832; SD 1.5 512 x 512,
    /// 512 x 768, 768 x 512. Every side is a multiple of 64 (the latent is 1/8 and the UNet halves it
    /// three times).
    public func size(xl: Bool) -> (width: Int, height: Int) {
        switch (self, xl) {
        case (.square, true): (1024, 1024)
        case (.portrait, true): (832, 1216)
        case (.landscape, true): (1216, 832)
        case (.square, false): (512, 512)
        case (.portrait, false): (512, 768)
        case (.landscape, false): (768, 512)
        }
    }

    /// Width / height.
    public func aspect(xl: Bool) -> Double {
        let s = size(xl: xl)
        return Double(s.width) / Double(s.height)
    }

    /// The shape whose aspect is closest to `aspect` (width / height), compared on a log scale so a
    /// 2:3 and a 3:2 are equally far from square.
    public static func closest(toAspect aspect: Double, xl: Bool = true, among shapes: [ImageShape] = ImageShape.allCases) -> ImageShape {
        guard aspect > 0, aspect.isFinite else { return .square }
        return shapes.min { abs(log($0.aspect(xl: xl) / aspect)) < abs(log($1.aspect(xl: xl) / aspect)) } ?? .square
    }

    /// The shape he asked for in words, if any ("portrait", "vertical", "landscape", "wide shot"…).
    public static func asked(in request: String?) -> ImageShape? {
        guard let request else { return nil }
        let lower = " " + request.lowercased() + " "
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        if has("\\b(landscape|horizontal|widescreen|wide (photo|pic|picture|shot|angle)|panoram(a|ic))\\b") { return .landscape }
        if has("\\b(portrait (mode|orientation|photo|pic|shot)|vertical|tall (photo|pic|picture|shot)|phone wallpaper|full[- ]length)\\b") { return .portrait }
        if has("\\b(square)\\b") { return .square }
        return nil
    }

    /// What a chat photo is drawn as when he doesn't say: full body is tall, a scene lying down or a
    /// wide view is wide, a close-up stays square, anything else is a phone-shaped portrait.
    /// `photoReal`: her photo-real character model draws close-ups in the tall frame, like the test
    /// pictures he picked (832 x 1216); a head-and-shoulders crop fills a portrait frame naturally.
    public static func automatic(request: String?, scene: String, framing: ImagePrompt.Framing, photoReal: Bool = false) -> ImageShape {
        if let asked = asked(in: request) { return asked }
        let lower = " " + [request ?? "", scene].joined(separator: " ").lowercased() + " "
        if lower.range(of: "\\b(lying|laying|lies|reclining|stretched out|sprawled|on (her|the|a) (back|side|stomach|belly)|sunbathing|view of the|skyline|beach scene)\\b", options: .regularExpression) != nil {
            return .landscape
        }
        switch framing {
        // Only a full-body shot gets the tall frame: a closer crop in a tall frame came out full body anyway
        // (the model fills the height with the rest of her).
        case .closeUp: return photoReal ? .portrait : .square
        case .detail, .waistUp: return .square
        case .fullBody: return .portrait
        }
    }
}

/// One installed or downloadable shape pack: the UNet (whole or two chunks) and the VAE decoder and
/// encoder at one latent shape, for one photo model.
public struct ShapePack: Codable, Sendable, Equatable {
    public let kind: String
    public let shape: ImageShape
    public let width: Int
    public let height: Int
    public let files: [PrivateModelManifest.File]

    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// The Core ML parts it holds, by top-level folder ("UnetChunk1.mlpackage", "VAEDecoder.mlmodelc").
    public var parts: [String] {
        Array(Set(files.compactMap { $0.path.split(separator: "/").first.map(String.init) })).sorted()
    }

    /// The top-level names in the square model's folder that this pack replaces (its UNet and VAE).
    public static func isReplaced(_ name: String) -> Bool {
        let stem = name.split(separator: ".").first.map(String.init) ?? name
        return stem == "Unet" || stem.hasPrefix("UnetChunk") || stem == "VAEDecoder" || stem == "VAEEncoder"
    }

    public var problems: [String] {
        var found: [String] = []
        if shape == .square { found.append("a square pack") }
        for file in files where file.path.hasPrefix("/") || file.path.split(separator: "/").contains("..") {
            found.append("bad path \(file.path)")
        }
        for file in files where !Self.isReplaced(String(file.path.split(separator: "/").first ?? "")) {
            found.append("unexpected part \(file.path)")
        }
        let stems = Set(parts.map { $0.split(separator: ".").first.map(String.init) ?? $0 })
        let unet = stems.contains("Unet") || (stems.contains("UnetChunk1") && stems.contains("UnetChunk2"))
        if !unet { found.append("missing Unet") }
        if !stems.contains("VAEDecoder") { found.append("missing VAEDecoder") }
        if width % 64 != 0 || height % 64 != 0 || width <= 0 || height <= 0 { found.append("bad size \(width) x \(height)") }
        return found
    }
}

/// `shapes.json` in the private shape-pack release.
public struct ShapePackManifest: Codable, Sendable, Equatable {
    public let format: Int
    public let packs: [ShapePack]

    public init(format: Int = 1, packs: [ShapePack]) {
        self.format = format
        self.packs = packs
    }

    public func packs(for kind: ImageModelSpec.Kind) -> [ShapePack] {
        packs.filter { $0.kind == kind.rawValue && $0.problems.isEmpty }
    }

    public func pack(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) -> ShapePack? {
        packs(for: kind).first { $0.shape == shape }
    }

    public var problems: [String] {
        var found: [String] = []
        if format != 1 { found.append("unknown format \(format)") }
        for pack in packs { found += pack.problems.map { "\(pack.kind) \(pack.shape.rawValue): \($0)" } }
        let assets = packs.flatMap(\.files).map(\.asset)
        if Set(assets).count != assets.count { found.append("an asset is listed twice") }
        return found
    }
}

/// Where the private releases live. Tags are fixed, never "latest", so a new photo-model release
/// can't change what these point at.
public enum PrivateReleases {
    public static let repo = "grahamdeno/hope-models"
    public static let shapesTag = "shapes-v1"
    /// Her character model's portrait and landscape packs: the shapes.json in her model's own release
    /// (`CharacterModel.tag`, converted from the same model). shapes-v2 held the illustrated ones.
    public static let characterShapesTag = CharacterModel.tag

    /// The release that holds `kind`'s portrait and landscape packs. Every other kind (his private
    /// model included) stays on shapes-v1, untouched.
    public static func shapesTag(for kind: ImageModelSpec.Kind) -> String {
        kind == .character ? characterShapesTag : shapesTag
    }
    public static let shapesManifest = "shapes.json"
    public static let chatTag = "chat-v1"
    public static let chatManifest = "chat.json"
}

extension Comics {
    /// The shape a panel is drawn at: the one closest to its frame on the page (a wide panel is drawn
    /// landscape, a tall one portrait), among the shapes installed. The cover is a whole page.
    public static func shape(for frame: Rect, available: [ImageShape], xl: Bool = true) -> ImageShape {
        guard frame.height > 0 else { return .square }
        let aspect = frame.width * pageAspect / frame.height
        return ImageShape.closest(toAspect: aspect, xl: xl, among: available.isEmpty ? [.square] : available)
    }

    public static func coverShape(available: [ImageShape], xl: Bool = true) -> ImageShape {
        ImageShape.closest(toAspect: pageAspect, xl: xl, among: available.isEmpty ? [.square] : available)
    }
}

extension PrivateModelManifest.File {
    /// For the app, which can't use the memberwise initializer across the module boundary.
    public static func make(asset: String, path: String, size: Int64, sha256: String) -> Self {
        Self(asset: asset, path: path, size: size, sha256: sha256)
    }
}

import Foundation

/// One file of a compiled Core ML Stable Diffusion model on Hugging Face.
public struct ImageModelFile: Sendable, Equatable {
    /// Path inside the model folder (relative to `ImageModelSpec.remoteFolder`).
    public let path: String
    public let sizeBytes: Int64
    /// SHA-256 published by Hugging Face for large (LFS) files; small files are checked by size.
    public let sha256: String?
}

public struct ImageModelSpec: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case sd15, sdxl, wai17, privateModel = "private"
        /// Her character model: the illustrated model with her character LoRA merged in (t139).
        case character
        /// Installed from one of his private GitHub releases (manifest, compiled on the phone).
        public var isPrivateRelease: Bool { self == .privateModel || self == .character }
    }
    public var id: String { kind.rawValue }
    public let kind: Kind
    public let displayName: String
    public let repo: String
    /// Folder in the repository that holds the compiled `.mlmodelc` resources.
    public let remoteFolder: String
    public let files: [ImageModelFile]
    /// Output size in pixels (square).
    public let imageSize: Int
    public var stepCount: Int
    /// True when the model includes the VAE encoder that image-to-image needs ("Her look from a photo").
    public var supportsReference: Bool {
        kind.isPrivateRelease || files.contains { $0.path.hasPrefix("VAEEncoder.mlmodelc/") }
    }

    /// Classifier-free guidance.
    public var guidanceScale: Float = 7.5
    /// DPM-Solver++ with Karras sigma spacing (what Illustrious models are tuned for).
    public var karras = false
    /// An illustrated (anime-style) model: tag-style prompts, quality tags, extra youth terms in the negative.
    public var illustrated = false
    /// Settings > Photos > Sharper photos runs only on illustrated models: the upscaler (`upscaler-v1`) is
    /// trained on anime art and spoils photo-real skin.
    public var sharpensWithUpscaler: Bool { illustrated }

    public var sizeBytes: Int64 { files.reduce(0) { $0 + $1.sizeBytes } }
    /// SDXL-family models: two text encoders, the XL pipeline, the SDXL VAE scale.
    public var isXL: Bool { kind != .sd15 }
    /// Latent scale factor of the VAE (encoder and decoder).
    public var latentScale: Float { isXL ? 0.13025 : 0.18215 }

    /// Path of a file in the repository (some repos keep the model at the top level).
    public func remotePath(_ file: ImageModelFile) -> String {
        remoteFolder.isEmpty ? file.path : remoteFolder + "/" + file.path
    }
}

public enum ImageModelCatalog {
    /// Stable Diffusion 1.5, 6-bit palettized, compiled for the Neural Engine (split einsum v2), 512 x 512.
    /// The safety checker is not downloaded. The VAE encoder is, for image-to-image from her reference photo.
    public static let sd15 = ImageModelSpec(
        kind: .sd15,
        displayName: "Stable Diffusion 1.5 (palettized, 512 x 512)",
        repo: "apple/coreml-stable-diffusion-v1-5-palettized",
        remoteFolder: "split_einsum_v2/compiled",
        files: [
            ImageModelFile(path: "TextEncoder.mlmodelc/analytics/coremldata.bin", sizeBytes: 207, sha256: "988cd33580bb5c09498f19a846dba6cd34ac01f41683271dadef857ef74f3a67"),
            ImageModelFile(path: "TextEncoder.mlmodelc/coremldata.bin", sizeBytes: 825, sha256: "3ed65fe33a7fdc432b88d6ec82934011db501c93ba7b4277a801f2e36e054d8b"),
            ImageModelFile(path: "TextEncoder.mlmodelc/metadata.json", sizeBytes: 2771, sha256: nil),
            ImageModelFile(path: "TextEncoder.mlmodelc/model.mil", sizeBytes: 208229, sha256: nil),
            ImageModelFile(path: "TextEncoder.mlmodelc/weights/weight.bin", sizeBytes: 139866304, sha256: "24f28d2ddfcd5bf5e5484e13e4ea7a2fcf10d3979c65c1c319aa06efbaa209bb"),
            ImageModelFile(path: "Unet.mlmodelc/analytics/coremldata.bin", sizeBytes: 207, sha256: "492ef32357f349b7e3683e6ae823721dbf3f0461024c8cb9e467de1838395ea3"),
            ImageModelFile(path: "Unet.mlmodelc/coremldata.bin", sizeBytes: 1207, sha256: "2932318a18ec5ea96e21fdaa24b97a48eb0114230bb41f7f1df973418a1acb42"),
            ImageModelFile(path: "Unet.mlmodelc/metadata.json", sizeBytes: 3705, sha256: nil),
            ImageModelFile(path: "Unet.mlmodelc/model.mil", sizeBytes: 3040467, sha256: nil),
            ImageModelFile(path: "Unet.mlmodelc/weights/weight.bin", sizeBytes: 645167616, sha256: "a278b99498e4f87e32e5e4faf05d576ad768a071bdce16741debf507439cd6dc"),
            ImageModelFile(path: "VAEDecoder.mlmodelc/analytics/coremldata.bin", sizeBytes: 207, sha256: "1a9d135ee5dbd3b459b0f29834916205c6b4209e48e865837d0d99c221b29702"),
            ImageModelFile(path: "VAEDecoder.mlmodelc/coremldata.bin", sizeBytes: 755, sha256: "a270b3c9dc565d860744d442e8927cf9c65bc5b17667a0489a7b857620ddbe65"),
            ImageModelFile(path: "VAEDecoder.mlmodelc/metadata.json", sizeBytes: 2472, sha256: nil),
            ImageModelFile(path: "VAEDecoder.mlmodelc/model.mil", sizeBytes: 181386, sha256: nil),
            ImageModelFile(path: "VAEDecoder.mlmodelc/weights/weight.bin", sizeBytes: 98993280, sha256: "bde01e1323a5e756198ef2ae52331f04f9c3043df796b0ccc7ca541321c0fde3"),
            ImageModelFile(path: "VAEEncoder.mlmodelc/analytics/coremldata.bin", sizeBytes: 207, sha256: "0911ab2348b7f2c228b1ffd421fbf834751773e5d3174a3dffa8584255b31ec7"),
            ImageModelFile(path: "VAEEncoder.mlmodelc/coremldata.bin", sizeBytes: 761, sha256: "d1038a67b5829a8ab067ccabee5fb542117ba733bd516216225f3dd7e80143d7"),
            ImageModelFile(path: "VAEEncoder.mlmodelc/metadata.json", sizeBytes: 2460, sha256: nil),
            ImageModelFile(path: "VAEEncoder.mlmodelc/model.mil", sizeBytes: 139736, sha256: nil),
            ImageModelFile(path: "VAEEncoder.mlmodelc/weights/weight.bin", sizeBytes: 68338112, sha256: "a1cf43e550e49a14d795b3402f07ece9a7cfbf405734dd73ce30881a8df6d771"),
            ImageModelFile(path: "merges.txt", sizeBytes: 524657, sha256: nil),
            ImageModelFile(path: "vocab.json", sizeBytes: 862328, sha256: nil),
        ],
        imageSize: 512,
        stepCount: 30,
        guidanceScale: 7,
        karras: true
    )

    /// Stable Diffusion XL base, compiled for iOS (split einsum, chunked UNet). For 8 GB phones only.
    /// Apple's iOS build has no VAE encoder, so SDXL uses her written look only, not the reference photo.
    public static let sdxl = ImageModelSpec(
        kind: .sdxl,
        displayName: "Stable Diffusion XL (iOS build)",
        repo: "apple/coreml-stable-diffusion-xl-base-ios",
        remoteFolder: "coreml-stable-diffusion-xl-base-ios_split_einsum_compiled",
        files: [
            ImageModelFile(path: "TextEncoder.mlmodelc/analytics/coremldata.bin", sizeBytes: 243, sha256: "ba0cd4cdb851a15a59e0610f198aeb8dbe24cc758d99922e65955a44f79dfc9f"),
            ImageModelFile(path: "TextEncoder.mlmodelc/coremldata.bin", sizeBytes: 860, sha256: "dce008301b82a1598022040d02303a414be207b0b12cd4510432281b6678a5f5"),
            ImageModelFile(path: "TextEncoder.mlmodelc/metadata.json", sizeBytes: 2804, sha256: nil),
            ImageModelFile(path: "TextEncoder.mlmodelc/model.mil", sizeBytes: 187532, sha256: nil),
            ImageModelFile(path: "TextEncoder.mlmodelc/weights/weight.bin", sizeBytes: 246145536, sha256: "72a0d48befc2a65462b0c320927d31b4b0c8bdcae383d357f4209de9bbc4d6d5"),
            ImageModelFile(path: "TextEncoder2.mlmodelc/analytics/coremldata.bin", sizeBytes: 243, sha256: "a6c5f66dbbbb69b15ab440424185a2775026f6661723158140531d0a8caf11a2"),
            ImageModelFile(path: "TextEncoder2.mlmodelc/coremldata.bin", sizeBytes: 860, sha256: "70b1249456151731abd5a48006cd0d08a424172fdeb104e59099e182882d13d0"),
            ImageModelFile(path: "TextEncoder2.mlmodelc/metadata.json", sizeBytes: 2809, sha256: nil),
            ImageModelFile(path: "TextEncoder2.mlmodelc/model.mil", sizeBytes: 490294, sha256: nil),
            ImageModelFile(path: "TextEncoder2.mlmodelc/weights/weight.bin", sizeBytes: 1389367424, sha256: "73ade7c979ddd33a1af71ecc581bdf4c5a5695f4c6adf6450ad0a914930d1459"),
            ImageModelFile(path: "UnetChunk1.mlmodelc/analytics/coremldata.bin", sizeBytes: 243, sha256: "b6911510036e3a9f3df8544d6f451625e8faa8dc9f9f4c024ae5e88cf9b170c5"),
            ImageModelFile(path: "UnetChunk1.mlmodelc/coremldata.bin", sizeBytes: 743, sha256: "4544dad1a05973f5c9298509782061ae5a6ccedf1cfce1dbf18e46735906863e"),
            ImageModelFile(path: "UnetChunk1.mlmodelc/metadata.json", sizeBytes: 6996, sha256: nil),
            ImageModelFile(path: "UnetChunk1.mlmodelc/model.mil", sizeBytes: 6353892, sha256: nil),
            ImageModelFile(path: "UnetChunk1.mlmodelc/weights/weight.bin", sizeBytes: 653930048, sha256: "c3157612374be1fdf8e5e61dbf6b8c2138fdc81dd70c8ed08e785e62657d85fa"),
            ImageModelFile(path: "UnetChunk2.mlmodelc/analytics/coremldata.bin", sizeBytes: 243, sha256: "338113769e38ebc471eb63a83b2a3a2497b8f0cc059a08c10cb3e6852896c75f"),
            ImageModelFile(path: "UnetChunk2.mlmodelc/coremldata.bin", sizeBytes: 672, sha256: "1301537bd8ad0f89575f8c2b1398664df2d05032d38113bc3e85288b645ab466"),
            ImageModelFile(path: "UnetChunk2.mlmodelc/metadata.json", sizeBytes: 6092, sha256: nil),
            ImageModelFile(path: "UnetChunk2.mlmodelc/model.mil", sizeBytes: 4107584, sha256: nil),
            ImageModelFile(path: "UnetChunk2.mlmodelc/weights/weight.bin", sizeBytes: 651783424, sha256: "3187aa81e7258dae2d80e0cb1060416f25265ea920e9be72642c24970caf9c52"),
            ImageModelFile(path: "VAEDecoder.mlmodelc/analytics/coremldata.bin", sizeBytes: 243, sha256: "055c412933973d54894c58716cd08be44f50057a7f37e17be97b2e93b64b6321"),
            ImageModelFile(path: "VAEDecoder.mlmodelc/coremldata.bin", sizeBytes: 809, sha256: "4492ee202d19fc3ed370a137f408e887fcf7ccf1fe957da9ed97bb7c9f9cab22"),
            ImageModelFile(path: "VAEDecoder.mlmodelc/metadata.json", sizeBytes: 2591, sha256: nil),
            ImageModelFile(path: "VAEDecoder.mlmodelc/model.mil", sizeBytes: 179220, sha256: nil),
            ImageModelFile(path: "VAEDecoder.mlmodelc/weights/weight.bin", sizeBytes: 98993280, sha256: "9de777d8a5be28417a49a2a284749105d97d2a1eb56d2bdb448d511c82061b3e"),
            ImageModelFile(path: "merges.txt", sizeBytes: 524657, sha256: nil),
            ImageModelFile(path: "vocab.json", sizeBytes: 862328, sha256: nil),
        ],
        imageSize: 768,
        stepCount: 20,
        guidanceScale: 7,
        karras: true
    )

    /// WAI-Illustrious SDXL v17, LocalMuse's Core ML conversion for iOS: 1024 x 1024, two 6-bit UNet
    /// chunks, VAE encoder included (so her look photos work), about 4.3 GB. Illustrated style.
    /// Downloaded only when picked in Settings; the other image model is then removed, and only one
    /// image model is ever loaded. License: Fair AI Public License 1.0-SD (shipped in the repo as
    /// LICENSE.md and downloaded with the model).
    public static let wai17 = ImageModelSpec(
        kind: .wai17,
        displayName: "WAI-Illustrious SDXL v17 (6-bit, 1024 x 1024)",
        repo: "LocalMuseAI/coreml-wai-illustrious-sdxl-v17-6bit",
        remoteFolder: "",
        files: [
            ImageModelFile(path: "LICENSE.md", sizeBytes: 7365, sha256: nil),
            ImageModelFile(path: "TextEncoder.mlmodelc/analytics/coremldata.bin", sizeBytes: 243, sha256: "6aae18025a7a25754f8367b541eb83819565b9dcc0320ea69b79daa053b16659"),
            ImageModelFile(path: "TextEncoder.mlmodelc/coremldata.bin", sizeBytes: 909, sha256: "7c83c150ecdfa1361d2290b703aa628e62748e2245351b5024ceaffc0859ea34"),
            ImageModelFile(path: "TextEncoder.mlmodelc/metadata.json", sizeBytes: 2952, sha256: nil),
            ImageModelFile(path: "TextEncoder.mlmodelc/model.mil", sizeBytes: 170343, sha256: nil),
            ImageModelFile(path: "TextEncoder.mlmodelc/weights/weight.bin", sizeBytes: 246145536, sha256: "5af12b89dc9ffaa1b95d2ae03529e87fe50912a7ca603ee64dafa70fa8be6058"),
            ImageModelFile(path: "TextEncoder2.mlmodelc/analytics/coremldata.bin", sizeBytes: 243, sha256: "55690a4bae17f1d00cbd81faa69687cf51e5fe41ecebf41486edd633f6a8e55f"),
            ImageModelFile(path: "TextEncoder2.mlmodelc/coremldata.bin", sizeBytes: 909, sha256: "d1ace20f221f3db6d22fd288fa5bd88fc1662bfe306a3ab8846aa2633e53b108"),
            ImageModelFile(path: "TextEncoder2.mlmodelc/metadata.json", sizeBytes: 3028, sha256: nil),
            ImageModelFile(path: "TextEncoder2.mlmodelc/model.mil", sizeBytes: 484020, sha256: nil),
            ImageModelFile(path: "TextEncoder2.mlmodelc/weights/weight.bin", sizeBytes: 758591232, sha256: "619c44fce4a0050eb15dbdc1e19ab8351df019f66f81a0bf5ae7b98791f33ea8"),
            ImageModelFile(path: "UnetChunk1.mlmodelc/analytics/coremldata.bin", sizeBytes: 243, sha256: "3f98cd5ea61d5c8930e8dcd0fe4108232eecf59eb856e5ffc0b875439ba1216f"),
            ImageModelFile(path: "UnetChunk1.mlmodelc/coremldata.bin", sizeBytes: 669, sha256: "df9fc6af09556e03da4d6a6bf2538be42aab919f23150bdf93939db64ad192bd"),
            ImageModelFile(path: "UnetChunk1.mlmodelc/metadata.json", sizeBytes: 6594, sha256: nil),
            ImageModelFile(path: "UnetChunk1.mlmodelc/model.mil", sizeBytes: 5245245, sha256: nil),
            ImageModelFile(path: "UnetChunk1.mlmodelc/weights/weight.bin", sizeBytes: 968067264, sha256: "cb22b8707a8304342511fc64f024feab2c40c0cd7a23a924a85ab640841a1901"),
            ImageModelFile(path: "UnetChunk2.mlmodelc/analytics/coremldata.bin", sizeBytes: 243, sha256: "58d236a0984d746f70e4ad8f039651bcc2d9aec545faac18d86f268badff5d03"),
            ImageModelFile(path: "UnetChunk2.mlmodelc/coremldata.bin", sizeBytes: 598, sha256: "3db997f0c88956719cf1ca8f5cd7cf38f9663c739ec64b8c7faf012db7183961"),
            ImageModelFile(path: "UnetChunk2.mlmodelc/metadata.json", sizeBytes: 5685, sha256: nil),
            ImageModelFile(path: "UnetChunk2.mlmodelc/model.mil", sizeBytes: 5459205, sha256: nil),
            ImageModelFile(path: "UnetChunk2.mlmodelc/weights/weight.bin", sizeBytes: 959821632, sha256: "d32ec9f25f31482bfae9d92b93ae7fddfd715d05f306253ce78ccb933c3dce6d"),
            ImageModelFile(path: "VAEDecoder.mlmodelc/analytics/coremldata.bin", sizeBytes: 243, sha256: "fc23f3efa60729038c380d54e2326463e5b565454381615d0d6f95cb0f39846a"),
            ImageModelFile(path: "VAEDecoder.mlmodelc/coremldata.bin", sizeBytes: 860, sha256: "99d760358450e8bd1904cbb564ed01dcdbc1933562e5a39492d34e8f755e7d86"),
            ImageModelFile(path: "VAEDecoder.mlmodelc/metadata.json", sizeBytes: 2655, sha256: nil),
            ImageModelFile(path: "VAEDecoder.mlmodelc/model.mil", sizeBytes: 177280, sha256: nil),
            ImageModelFile(path: "VAEDecoder.mlmodelc/weights/weight.bin", sizeBytes: 197977216, sha256: "7631d6b747e772c3da7be0860765f8893776fac46160132cce7d2ba15f2e3948"),
            ImageModelFile(path: "VAEEncoder.mlmodelc/analytics/coremldata.bin", sizeBytes: 243, sha256: "eae31a4bd2d1a5045782607d6bc03ff623d91fb26643329d041e6f229c29a46e"),
            ImageModelFile(path: "VAEEncoder.mlmodelc/coremldata.bin", sizeBytes: 864, sha256: "29ce512f9d032e18cd26f1ae8353d684444504f66941ed1a00aa8f3ff51153eb"),
            ImageModelFile(path: "VAEEncoder.mlmodelc/metadata.json", sizeBytes: 2639, sha256: nil),
            ImageModelFile(path: "VAEEncoder.mlmodelc/model.mil", sizeBytes: 135897, sha256: nil),
            ImageModelFile(path: "VAEEncoder.mlmodelc/weights/weight.bin", sizeBytes: 136668992, sha256: "37234e51b30412a58500a16f43ef94bf50f867c952bdbd6333613dd7063adc83"),
            ImageModelFile(path: "merges.txt", sizeBytes: 524619, sha256: nil),
            ImageModelFile(path: "vocab.json", sizeBytes: 1059962, sha256: nil),
        ],
        imageSize: 1024,
        stepCount: 20,
        guidanceScale: 6,
        karras: true,
        illustrated: true
    )

    public static let all = [sd15, sdxl, wai17]

    /// A private SDXL-family model from his own private GitHub release (see `PrivateModelManifest`).
    /// Its files come from the release's manifest and are compiled on the phone, so none are listed here.
    public static let privateModel = ImageModelSpec(
        kind: .privateModel,
        displayName: "Your GitHub model (latest release)",
        repo: "",
        remoteFolder: "",
        files: [],
        imageSize: 1024,
        stepCount: 20,
        guidanceScale: 6,
        karras: true,
        illustrated: true
    )

    /// Her character model, from the fixed private release `CharacterModel.tag`: since wren-photo-v1 a
    /// photo-real model (CyberRealistic XL with her LoRA), so plain photo prompts, not anime tags.
    public static let character = ImageModelSpec(
        kind: .character,
        displayName: "Wren (photo-real)",
        repo: "",
        remoteFolder: "",
        files: [],
        imageSize: 1024,
        stepCount: 20,
        // 4.5, as on the pod test pictures he picked.
        guidanceScale: 4.5,
        karras: true,
        illustrated: false
    )

    public static func spec(_ kind: ImageModelSpec.Kind) -> ImageModelSpec {
        switch kind {
        case .sd15: sd15
        case .sdxl: sdxl
        case .wai17: wai17
        case .privateModel: privateModel
        case .character: character
        }
    }

    /// SDXL models (Apple's and WAI-Illustrious) are offered only on phones that get the 8B chat model.
    public static func canUseSDXL(physicalMemory: UInt64) -> Bool {
        physicalMemory >= ModelCatalog.eightGBThreshold
    }
}

/// The manifest published next to a private model's files in a GitHub release. Lists every asset,
/// where it goes in the model folder, and its size and SHA-256. Core ML packages (`*.mlpackage`) are
/// compiled on the phone after download.
/// Private model releases that must be replaced on the phone.
public enum PrivateModelRelease {
    /// illustrated-v1 shipped a first text encoder (CLIP-L) whose weights were never loaded during
    /// conversion (it was left at its random start), so every prompt gave nonsense conditioning and
    /// every picture came out as the same colored texture with no subject.
    public static let broken: Set<String> = ["illustrated-v1"]

    /// True when an installed private model has to be downloaded again. Installs made before the
    /// release tag was kept (build 12 and earlier) were all illustrated-v1.
    public static func needsReplacing(installedTag: String?) -> Bool {
        guard let tag = installedTag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty else { return true }
        return broken.contains(tag)
    }

    /// The release the update check falls back to when "latest" isn't a photo model (Graham's
    /// illustrated model, the one he had before her character model).
    public static let fallbackTag = "illustrated-v2"

    /// True only for a complete private photo model release: a manifest.json plus the Core ML parts
    /// (a UNet), not a broken release and not her retired character model. Training sets, LoRA files,
    /// chat models and shape packs also live in that repository, and one of them can be marked
    /// "latest"; it must never show as a photo model update (2026-12-08: a training-set release did,
    /// and Update failed with "The release has no manifest.json").
    public static func isPhotoModel(tag: String, assetNames: [String]) -> Bool {
        let tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, !broken.contains(tag), tag != CharacterModel.tag else { return false }
        return assetNames.contains("manifest.json") && assetNames.contains { $0.localizedCaseInsensitiveContains("unet") }
    }
}

public struct PrivateModelManifest: Codable, Sendable, Equatable {
    public struct File: Codable, Sendable, Equatable {
        public let asset: String
        public let path: String
        public let size: Int64
        public let sha256: String
    }
    public let format: Int
    public let name: String
    public let base: String
    public let imageSize: Int
    public let files: [File]

    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// The Core ML packages to compile, by top-level folder name (e.g. "UnetChunk1.mlpackage").
    public var packages: [String] {
        Array(Set(files.compactMap { file in
            file.path.split(separator: "/").first.map(String.init).flatMap { $0.hasSuffix(".mlpackage") ? $0 : nil }
        })).sorted()
    }

    /// Problems that make the manifest unusable: unknown format, a path escaping the folder, missing
    /// parts the SDXL pipeline needs.
    public var problems: [String] {
        var found: [String] = []
        if format != 1 { found.append("unknown format \(format)") }
        if base != "sdxl" { found.append("only SDXL-family models are supported") }
        for file in files where file.path.hasPrefix("/") || file.path.split(separator: "/").contains("..") {
            found.append("bad path \(file.path)")
        }
        let needed = ["TextEncoder", "TextEncoder2", "VAEDecoder"]
        for name in needed where !packages.contains(name + ".mlpackage") { found.append("missing \(name)") }
        let unet = packages.contains("Unet.mlpackage") || (packages.contains("UnetChunk1.mlpackage") && packages.contains("UnetChunk2.mlpackage"))
        if !unet { found.append("missing Unet") }
        for name in ["vocab.json", "merges.txt"] where !files.contains(where: { $0.path == name }) { found.append("missing \(name)") }
        return found
    }

    /// "owner/name", letters, digits, dot, dash and underscore only.
    public static func isValidRepo(_ repo: String) -> Bool {
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return parts.allSatisfy { !$0.isEmpty && $0.unicodeScalars.allSatisfy(allowed.contains) }
    }
}

/// Her character model: a photo-real SDXL model (CyberRealistic XL) with her character LoRA merged into
/// the UNet, packed as the private release `wren-photo-v1` (portrait and landscape packs in the same
/// release's shapes.json). Before it: the illustrated `illustrated-v2-premium-e06`. She's an original fictional adult. The trigger word
/// and a short look from the training captions lead her description; nothing else changes (the same
/// adult rules and checks apply to every prompt).
public enum CharacterModel {
    public static let tag = "wren-photo-v1"
    public static let trigger = "hopechar"
    /// What `tag` has merged into its UNet, for the photo diagnostics: her LoRA and the strength it was
    /// baked at (the pick Graham confirmed on 2026-12-05). There is no runtime LoRA on the phone.
    public static let mergedLoRA = "hopechar-v3-cr-yg-r64-000012 at 0.8, merged into CyberRealistic XL"
    /// Model files of `tag` (20 of the 21 release assets; the manifest is the other one).
    public static let downloadBytes: Int64 = 3_120_919_989
    /// UserDefaults key written when a character install finishes. The app builds the same string
    /// as `character` + `ModelTag`.
    public static let installedTagKey = "characterModelTag"
    /// Her short look: trigger, adult marker, age and eyes. The trigger carries the rest of her look.
    public static let look = "hopechar, adult woman, late 20s, brown eyes"
    /// Her age words (she is 28). On an illustrated model drawing her it stands in for the illustrated
    /// "mature female" tag. The adult marker ("adult woman") and every adult check stay.
    public static let ageTag = "late 20s"

    /// True when the character model already on the phone is not `tag`. `installedTag` is the
    /// value stored at `installedTagKey`. A missing or blank tag is an install from before the
    /// tag was kept. A phone with no character files downloads either way; this is for a folder
    /// that is already there.
    public static func needsReplacing(installedTag: String?) -> Bool {
        guard let installed = installedTag?.trimmingCharacters(in: .whitespacesAndNewlines), !installed.isEmpty else {
            return true
        }
        return installed != tag
    }

    /// The character folder is this build's release. The ready marker alone is not enough: an
    /// older release stays on disk until `installedTag` matches `tag`.
    public static func isInstalledCurrent(filesPresent: Bool, installedTag: String?) -> Bool {
        filesPresent && !needsReplacing(installedTag: installedTag)
    }

    /// The photo style for `kind`: her photo-real character model always draws Realistic (Painterly's
    /// "semi-realistic, painterly" words would undo what it is for); every other model uses his setting.
    public static func style(for kind: ImageModelSpec.Kind, saved: String?) -> ImagePrompt.Style {
        kind == .character && !ImageModelCatalog.character.illustrated ? .realistic : (ImagePrompt.Style(rawValue: saved ?? "") ?? .painterly)
    }

    /// Her description for this model: the trigger and the short trained look only (her saved look
    /// words could fight what the model learned).
    public static func appearance(for kind: ImageModelSpec.Kind, saved: String) -> String {
        kind == .character ? look : saved
    }
}

/// Whether his GitHub "latest" release was trained on her. The private model is whatever release is
/// marked Latest in his models repo, which can be a plain base model with no training of her; her
/// character model (`CharacterModel.tag`) is the one with her likeness. A release counts as hers when
/// its tag, name or notes carry her trigger word.
public enum PrivateModelLikeness {
    public static func hasHer(tag: String, name: String?, notes: String?) -> Bool {
        [tag, name ?? "", notes ?? ""].contains { $0.range(of: CharacterModel.trigger, options: .caseInsensitive) != nil }
    }

    /// True when photos on `kind` won't look like her: every model but her character model, and his
    /// GitHub model unless its release is known to carry her training.
    public static func isUntrained(_ kind: ImageModelSpec.Kind, hasHer: Bool?) -> Bool {
        switch kind {
        case .character: false
        case .privateModel: hasHer != true
        default: true
        }
    }

    /// The confirmation before switching to (or downloading) a model that isn't trained on her.
    public static let confirmTitle = "Switch to an untrained photo model?"
    public static let confirmMessage = "You're switching to an image model that isn't trained on her. Her face and body won't match your training."
    public static let confirmButton = "Switch anyway"

    /// Shown under the photo model when photos use his GitHub model. `hasHer` nil means not checked yet.
    public static func cardWarning(hasHer: Bool?) -> String? {
        switch hasHer {
        case true?: nil
        case false?: "Not trained on her: her face and body come from the words alone, not your training. Her character model is the one trained on her."
        case nil: "This may be a plain base model, not trained on her. Her character model is the one trained on her. Check for updates to find out."
        }
    }

    /// The footer of the one-time download of his GitHub model.
    public static func downloadNote(hasHer: Bool?) -> String {
        let base = "Downloads the release marked Latest in your models repo (about 3 GB; keep Hope open), checks every file and prepares it on this phone. The model in use now stays for Switch back."
        switch hasHer {
        case true?: return base + " That release includes her training."
        case false?: return base + " That release has no training of her, so photos won't look like her. For her likeness keep Her character model."
        case nil: return base + " Unless that release was trained on her, photos won't look like her. For her likeness keep Her character model."
        }
    }
}

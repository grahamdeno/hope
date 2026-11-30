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
    public enum Kind: String, Sendable, Codable { case sd15, sdxl }
    public var id: String { kind.rawValue }
    public let kind: Kind
    public let displayName: String
    public let repo: String
    /// Folder in the repository that holds the compiled `.mlmodelc` resources.
    public let remoteFolder: String
    public let files: [ImageModelFile]
    /// Output size in pixels (square).
    public let imageSize: Int
    public let stepCount: Int
    /// True when the model includes the VAE encoder that image-to-image needs ("Her look from a photo").
    public var supportsReference: Bool { files.contains { $0.path.hasPrefix("VAEEncoder.mlmodelc/") } }

    public var sizeBytes: Int64 { files.reduce(0) { $0 + $1.sizeBytes } }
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
        stepCount: 25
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
        stepCount: 20
    )

    public static func spec(_ kind: ImageModelSpec.Kind) -> ImageModelSpec {
        kind == .sdxl ? sdxl : sd15
    }

    /// SDXL is offered only on phones that get the 8B chat model.
    public static func canUseSDXL(physicalMemory: UInt64) -> Bool {
        physicalMemory >= ModelCatalog.eightGBThreshold
    }
}

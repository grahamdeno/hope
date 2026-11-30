import Foundation

/// A GGUF model the app can download from Hugging Face.
public struct ModelSpec: Sendable, Equatable, Identifiable {
    public var id: String { fileName }
    public let displayName: String
    /// Hugging Face repository id.
    public let repo: String
    public let fileName: String
    public let sizeBytes: Int64
    /// SHA-256 of the file, as published by Hugging Face (LFS oid).
    public let sha256: String

    public var downloadURL: URL {
        URL(string: "https://huggingface.co/\(repo)/resolve/main/\(fileName)")!
    }
}

public enum ModelCatalog {
    /// Llama 3.1 8B Lexi Uncensored V2, IQ4_XS, about 4.45 GB: about 0.47 GB smaller than Q4_K_M at
    /// nearly the same quality, which leaves room for the 8192-token context on a ~6 GB app limit.
    public static let standard = ModelSpec(
        displayName: "Llama 3.1 8B Lexi Uncensored V2 (IQ4_XS)",
        repo: "bartowski/Llama-3.1-8B-Lexi-Uncensored-V2-GGUF",
        fileName: "Llama-3.1-8B-Lexi-Uncensored-V2-IQ4_XS.gguf",
        sizeBytes: 4_447_667_488,
        sha256: "b7dc7ca8e50fce1d7541873ec066b0e528f1d7590e37b9f5f3a173219c81927a"
    )

    /// The same model at Q4_K_M (about 4.9 GB), what earlier builds downloaded. Still recognised, and
    /// replaced by `standard` in the background.
    public static let legacyStandard = ModelSpec(
        displayName: "Llama 3.1 8B Lexi Uncensored V2 (Q4_K_M)",
        repo: "bartowski/Llama-3.1-8B-Lexi-Uncensored-V2-GGUF",
        fileName: "Llama-3.1-8B-Lexi-Uncensored-V2-Q4_K_M.gguf",
        sizeBytes: 4_920_739_104,
        sha256: "376ac398dc4542c4bd29b679b9f63f4988f0c032b327cadbe82909cd8eb12539"
    )

    /// Llama 3.2 3B Instruct abliterated, Q4_K_M (GGUF file type 15), about 2 GB.
    public static let compact = ModelSpec(
        displayName: "Llama 3.2 3B Instruct abliterated (Q4_K_M)",
        repo: "QuantFactory/Llama-3.2-3B-Instruct-abliterated-GGUF",
        fileName: "Llama-3.2-3B-Instruct-abliterated.Q4_K_M.gguf",
        sizeBytes: 2_019_377_472,
        sha256: "e1f2b428e316d8bd1cb5ca13e9649329e299d951fbcee6b3cd0e9f1d646c9fa7"
    )

    public static let all = [standard, compact, legacyStandard]

    /// An 8 GB iPhone reports a little under 8,000,000,000 bytes of physical memory, so the
    /// line sits at 7 GB. Anything below it gets the 3B model.
    public static let eightGBThreshold: UInt64 = 7_000_000_000

    public static func pick(physicalMemory: UInt64) -> ModelSpec {
        physicalMemory >= eightGBThreshold ? standard : compact
    }

    public static func spec(forFileName name: String) -> ModelSpec? {
        all.first { $0.fileName == name }
    }

    /// The model an installed file should be replaced with, if any (Q4_K_M 8B to IQ4_XS 8B).
    public static func upgrade(from fileName: String) -> ModelSpec? {
        fileName == legacyStandard.fileName ? standard : nil
    }
}

/// Load settings for llama.cpp.
public struct LoadSettings: Sendable, Equatable {
    public var contextTokens: Int
    public var temperature: Float
    public var topP: Float
    public var repeatPenalty: Float

    public static let fullContext = 8192
    public static let tightContext = 4096
    public static let defaultTemperature: Float = 0.8
    public static let topP: Float = 0.9
    public static let repeatPenalty: Float = 1.1

    /// 8192 tokens to start; 4096 when the memory left after loading the weights is tight.
    /// - Parameters:
    ///   - availableMemory: bytes the process may still allocate before loading.
    ///   - modelBytes: size of the GGUF file.
    public static func contextTokens(availableMemory: UInt64, modelBytes: Int64) -> Int {
        guard availableMemory > 0 else { return fullContext }
        let headroom = Int64(availableMemory) - modelBytes
        // The KV cache is 8-bit: 8192 tokens for an 8B Llama is about 0.55 GB, plus about 0.4 GB of
        // compute buffers and a safety margin. (With the old f16 cache the bar was 1.8 GB, which an
        // iPhone 17 Pro's ~6.5 GB app limit minus the 4.9 GB model missed, so it ran at 4096. The
        // 4.45 GB IQ4_XS file leaves about 1.5 GB under a ~6 GB limit, enough for 8192.)
        return headroom >= 1_300_000_000 ? fullContext : tightContext
    }

    public static func make(availableMemory: UInt64, modelBytes: Int64, temperature: Float = defaultTemperature) -> LoadSettings {
        LoadSettings(
            contextTokens: contextTokens(availableMemory: availableMemory, modelBytes: modelBytes),
            temperature: temperature,
            topP: topP,
            repeatPenalty: repeatPenalty
        )
    }
}

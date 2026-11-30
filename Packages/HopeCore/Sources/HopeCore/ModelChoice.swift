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
    /// Llama 3.1 8B Lexi Uncensored V2, Q4_K_M (GGUF file type 15), about 4.9 GB.
    public static let standard = ModelSpec(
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

    public static let all = [standard, compact]

    /// An 8 GB iPhone reports a little under 8,000,000,000 bytes of physical memory, so the
    /// line sits at 7 GB. Anything below it gets the 3B model.
    public static let eightGBThreshold: UInt64 = 7_000_000_000

    public static func pick(physicalMemory: UInt64) -> ModelSpec {
        physicalMemory >= eightGBThreshold ? standard : compact
    }

    public static func spec(forFileName name: String) -> ModelSpec? {
        all.first { $0.fileName == name }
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
        // iPhone 17 Pro's ~6.5 GB app limit minus the 4.9 GB model missed, so it ran at 4096.)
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

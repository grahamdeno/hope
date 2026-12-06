import Foundation

/// A GGUF kept in the private hope-models release (tag `PrivateReleases.chatTag`). Files over GitHub's
/// 2 GB asset limit are split into parts; the phone joins them in order and checks the whole file.
public struct HostedModel: Sendable, Equatable, Identifiable {
    public struct Part: Sendable, Equatable {
        public let asset: String
        public let size: Int64
        public let sha256: String
        public init(asset: String, size: Int64, sha256: String) {
            self.asset = asset
            self.size = size
            self.sha256 = sha256
        }
    }

    public let id: String
    public let displayName: String
    public let fileName: String
    public let size: Int64
    public let sha256: String
    /// Where the weights come from (fine-tune author and GGUF quantizer on Hugging Face).
    public let source: String
    public let parts: [Part]
    /// The hope-models release that holds the parts. `chat-v1` for the first models; each retrain gets its own
    /// release, so a new model never replaces files an older build still downloads.
    public var releaseTag: String = PrivateReleases.chatTag

    /// The parts add up to the whole file.
    public var partsAddUp: Bool { parts.reduce(0) { $0 + $1.size } == size && !parts.isEmpty }
}

/// The chat models he can switch between in Settings. Only one is loaded at a time; the ones he has
/// downloaded stay on the phone so switching back is a reload, not a download.
public enum ChatModelChoice: String, CaseIterable, Sendable, Identifiable, Codable {
    /// The model every build so far used (Llama 3.1 8B Lexi, from Hugging Face).
    case lexi
    case stheno
    case lunaris
    /// Lunaris with the Wren LoRA (pass 3, Dec 2 2026) merged in: the default from build 30 (the next TestFlight build after 29).
    case wren
    /// Wren retrained (Dec 5 2026): new generated chats in the app's own prompt layout, judged against Wren 1.
    /// Offered to try from Settings; Wren 1 stays the default until he picks this one.
    case wren2
    /// Wren 2.2 (Dec 6 2026): Wren 2 plus preference training (bolder banter) and safety pairs (a clear no on any
    /// hint of someone under 18). Offered to try from Settings; Wren 1 stays the default until he picks it.
    case wren22

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .lexi: "Lexi (current)"
        case .stheno: "Stheno 3.2"
        case .lunaris: "Lunaris"
        case .wren: "Wren (Lunaris)"
        case .wren2: "Wren 2"
        case .wren22: "Wren 2.2"
        }
    }

    public var detail: String {
        switch self {
        case .lexi: "Llama 3.1 8B Lexi Uncensored V2, the model she has used so far."
        case .stheno: "Sao10K's Llama 3 8B roleplay fine-tune, known for staying in character."
        case .lunaris: "Sao10K's Llama 3 8B merge, known for creative, varied replies."
        case .wren: "Lunaris trained on her own voice, family and history (Wren LoRA, pass 3), merged."
        case .wren2: "Lunaris retrained to follow whatever her details say, with sharper banter, photo lines, stories and memory notes."
        case .wren22: "Wren 2 tuned toward her best-rated lines: bolder, more specific banter. Sends photos more often."
        }
    }

    public var hosted: HostedModel? {
        switch self {
        case .lexi: nil
        case .stheno: HostedCatalog.stheno
        case .lunaris: HostedCatalog.lunaris
        case .wren: HostedCatalog.wren
        case .wren2: HostedCatalog.wren2
        case .wren22: HostedCatalog.wren22
        }
    }

    public var fileName: String { hosted?.fileName ?? ModelCatalog.standard.fileName }
    public var sizeBytes: Int64 { hosted?.size ?? ModelCatalog.standard.sizeBytes }

    /// The choices offered on a phone: the alternatives are 8B models, so only phones that get the 8B.
    public static func offered(physicalMemory: UInt64) -> [ChatModelChoice] {
        physicalMemory >= ModelCatalog.eightGBThreshold ? allCases : []
    }
}

public enum HostedCatalog {
    /// Sao10K L3 8B Stheno v3.2, IQ4_XS (bartowski), about 4.45 GB, three parts.
    public static let stheno = HostedModel(
        id: "stheno-3.2",
        displayName: "Stheno 3.2 (L3 8B, IQ4_XS)",
        fileName: "L3-8B-Stheno-v3.2-IQ4_XS.gguf",
        size: 4447662624,
        sha256: "848115a3cd1b49c7a95eb73c4394aca0c509255d1a625b1b47499a33e29a784a",
        source: "Sao10K/L3-8B-Stheno-v3.2 via bartowski/L3-8B-Stheno-v3.2-GGUF",
        parts: [
                .init(asset: "L3-8B-Stheno-v3.2-IQ4_XS.gguf.part00", size: 1600000000, sha256: "949f59afcc0b05ab883fff39bbbf2aec6464b7af5bc6041e9035e2c5505a5d45"),
                .init(asset: "L3-8B-Stheno-v3.2-IQ4_XS.gguf.part01", size: 1600000000, sha256: "ef248c0b26b6363a83da544e2a67c9c1de220fbb79c7290c3713647c4642ac19"),
                .init(asset: "L3-8B-Stheno-v3.2-IQ4_XS.gguf.part02", size: 1247662624, sha256: "ae8b14238cbf58a84ba0453f54d78f860ac11bd59b5797403914c0e81997b1c5"),
        ]
    )

    /// Sao10K L3 8B Lunaris v1, IQ4_XS (bartowski), about 4.45 GB, three parts.
    public static let lunaris = HostedModel(
        id: "lunaris-1",
        displayName: "Lunaris 1 (L3 8B, IQ4_XS)",
        fileName: "L3-8B-Lunaris-v1-IQ4_XS.gguf",
        size: 4447662624,
        sha256: "b8a1627a007f04bbf34d8ef33e0248bcccb417d1fd608f7fcd4a1d5276e27837",
        source: "Sao10K/L3-8B-Lunaris-v1 via bartowski/L3-8B-Lunaris-v1-GGUF",
        parts: [
                .init(asset: "L3-8B-Lunaris-v1-IQ4_XS.gguf.part00", size: 1600000000, sha256: "9b83fc851f1f40dc690f30bdf0841ddd24a04c3c38040bb3d93b4d9e450670c8"),
                .init(asset: "L3-8B-Lunaris-v1-IQ4_XS.gguf.part01", size: 1600000000, sha256: "9eb94ba90ab5ed09b81402bb20f69c1bd741f899e8be8ef7efc439c047c86927"),
                .init(asset: "L3-8B-Lunaris-v1-IQ4_XS.gguf.part02", size: 1247662624, sha256: "d287d60fccfae53e07e5b887e9d1bdf4becb15a9c340a2d4dfcb45943fc6df1b"),
        ]
    )

    /// Sao10K L3 8B Lunaris v1 with the Wren LoRA (pass 3, epoch 2, Dec 2 2026) merged in, then quantized
    /// to IQ4_XS with bartowski's imatrix. About 4.45 GB, three parts. Same Llama 3 template and tokenizer.
    public static let wren = HostedModel(
        id: "wren-lunaris-1",
        displayName: "Wren 1 (Lunaris L3 8B + Wren LoRA, IQ4_XS)",
        fileName: "L3-8B-Lunaris-v1-Wren-IQ4_XS.gguf",
        size: 4447662912,
        sha256: "e0cd0a19fbb7e799fad695bec1be25c1f6eac6506fe162ef55f67b893202a169",
        source: "Sao10K/L3-8B-Lunaris-v1 + Wren LoRA (pass 3), merged, IQ4_XS",
        parts: [
                .init(asset: "L3-8B-Lunaris-v1-Wren-IQ4_XS.gguf.part00", size: 1992294400, sha256: "6166133137fda1dc20d71ed3c98479266f9bfe4ffa1169a99333af3e299d0a9e"),
                .init(asset: "L3-8B-Lunaris-v1-Wren-IQ4_XS.gguf.part01", size: 1992294400, sha256: "922d6fe0afc4c2ddae25ba7d84cb4c96219a33b24ad3116201f18cd926b28553"),
                .init(asset: "L3-8B-Lunaris-v1-Wren-IQ4_XS.gguf.part02", size: 463074112, sha256: "b0de4e6f43598b3c9199ff948dd9f30d02c41f1842e8d908395d48f7fadcf3a9"),
        ]
    )

    /// Wren 2 (Dec 5 2026): Sao10K L3 8B Lunaris v1 with a fresh bf16 LoRA (r32, 3 epochs) trained on generated
    /// chats in the app's prompt layout, merged, then quantized to IQ4_XS with its own importance matrix.
    /// About 4.45 GB, three parts, in its own release. Same Llama 3 template and tokenizer; stops on <|eot_id|>.
    public static let wren2 = HostedModel(
        id: "wren-lunaris-2",
        displayName: "Wren 2 (Lunaris L3 8B, retrained, IQ4_XS)",
        fileName: "L3-8B-Lunaris-v1-Wren2-IQ4_XS.gguf",
        size: 4447662880,
        sha256: "b0d2c2a4b164f3886b6d6d7ac93366543ac5da108a12a0145780d96566c7c07e",
        source: "Sao10K/L3-8B-Lunaris-v1 + Wren 2 LoRA, merged, IQ4_XS",
        parts: [
                .init(asset: "L3-8B-Lunaris-v1-Wren2-IQ4_XS.gguf.part00", size: 1992294400, sha256: "cde7344c9ba10106066ddc91e580b4c6b48b0ecda16342b0cd96708c80664f7f"),
                .init(asset: "L3-8B-Lunaris-v1-Wren2-IQ4_XS.gguf.part01", size: 1992294400, sha256: "01c634008c3deba06f39c1c0993d21b6091f6f5b17a804ed9130ac206c1a495b"),
                .init(asset: "L3-8B-Lunaris-v1-Wren2-IQ4_XS.gguf.part02", size: 463074080, sha256: "2d34b3d1152d46a2c8efa57d34505aa67aec4b4c544ad3ddee47374270b6fb18"),
        ],
        releaseTag: "wren2-chat-2026-12-05"
    )

    /// Wren 2.2 (Dec 6 2026): Wren 2's LoRA after one epoch of preference training on judged best-of-six replies
    /// plus safety pairs, merged into Lunaris, IQ4_XS with its own importance matrix. About 4.45 GB, three parts, in its
    /// own release. Same Llama 3 template and tokenizer; stops on <|eot_id|>.
    public static let wren22 = HostedModel(
        id: "wren-lunaris-2-2",
        displayName: "Wren 2.2 (Lunaris L3 8B, preference-tuned, IQ4_XS)",
        fileName: "L3-8B-Lunaris-v1-Wren22-IQ4_XS.gguf",
        size: 4447662880,
        sha256: "649f518434c607f88b461f98450523563d8679d79ee4e62179c9e48c635016ca",
        source: "Sao10K/L3-8B-Lunaris-v1 + Wren 2.2 LoRA, merged, IQ4_XS",
        parts: [
                .init(asset: "L3-8B-Lunaris-v1-Wren22-IQ4_XS.gguf.part00", size: 1992294400, sha256: "06506bbda5d2ff12be7d4af4caa44da317451d807113bfd3732022047de599dd"),
                .init(asset: "L3-8B-Lunaris-v1-Wren22-IQ4_XS.gguf.part01", size: 1992294400, sha256: "5884e718b7c3affd6485a3e0ac897800fb98d789e80934ab54a680a4c804f3a8"),
                .init(asset: "L3-8B-Lunaris-v1-Wren22-IQ4_XS.gguf.part02", size: 463074080, sha256: "06668d805ee38e4ce38b6f2fa7d31b0af38fd07ca2904b02981833c2649d21dc"),
        ],
        releaseTag: "wren22c-chat-2026-12-06"
    )

    /// Llama 3.2 1B Instruct, Q4_0 (bartowski), about 0.77 GB: the draft model for speculative decoding.
    /// Same tokenizer as every Llama 3 / 3.1 8B above (128,256 tokens), so its guesses can be checked directly.
    public static let draft = HostedModel(
        id: "draft-llama-3.2-1b",
        displayName: "Llama 3.2 1B Instruct (Q4_0, draft model)",
        fileName: "Llama-3.2-1B-Instruct-Q4_0.gguf",
        size: 773025920,
        sha256: "fa0390e7c043f89ae1847bd6682d748041a99d4ef3de0e0b27d33b6af97a8be8",
        source: "meta-llama/Llama-3.2-1B-Instruct via bartowski/Llama-3.2-1B-Instruct-GGUF",
        parts: [
                .init(asset: "Llama-3.2-1B-Instruct-Q4_0.gguf", size: 773025920, sha256: "fa0390e7c043f89ae1847bd6682d748041a99d4ef3de0e0b27d33b6af97a8be8"),
        ]
    )

    public static let all = [wren, wren2, wren22, lunaris, stheno, draft]
}

/// Speculative decoding: the small draft model guesses a few tokens, the chat model checks them all in
/// one batch and keeps the ones it would have picked itself (sampled with its own sampler, so replies
/// read the same as without the draft).
public enum Speculative {
    /// Tokens the draft guesses per round.
    public static let draftTokens = 6
    /// Memory kept free after both models are loaded, for the chat model's 8192-token cache and buffers.
    public static let headroom: Int64 = 1_500_000_000

    /// The draft is loaded only when both models and the full context still fit.
    public static func canUseDraft(availableMemory: UInt64, modelBytes: Int64, draftBytes: Int64) -> Bool {
        guard availableMemory > 0 else { return false }
        return Int64(availableMemory) - modelBytes - draftBytes >= headroom
    }

    /// One round of checking. `drafted` are the guesses; `sample(i)` is the chat model's own pick
    /// after the prompt plus `drafted[0..<i]` (called in order, at most `drafted.count + 1` times).
    /// Returns the tokens to emit: the guesses it agreed with, then its own pick where it first
    /// disagreed (or one more after all of them), and how many guesses were accepted.
    public static func verify<T: Equatable>(drafted: [T], sample: (Int) -> T?) -> (tokens: [T], accepted: Int) {
        var out: [T] = []
        for i in 0...drafted.count {
            guard let picked = sample(i) else { return (out, min(out.count, drafted.count)) }
            out.append(picked)
            if i == drafted.count || picked != drafted[i] { return (out, i) }
        }
        return (out, drafted.count)
    }
}

/// How much of the conversation goes into each reply. Trimmed for speed: every token here is read
/// again whenever the cache is cold (after a photo, which unloads the chat model).
public enum ContextTrim {
    /// Once there is a running summary, the recent turns are capped at this many tokens; older turns
    /// are covered by the summary and the recalled moments.
    public static let turnTokensWithSummary = 3000
    /// Remembered facts in the system prompt (was 700).
    public static let memoryBudget = 450
    /// Older moments recalled into his turn by similarity (was 4).
    public static let recalledMoments = 2
    /// Hearted replies of hers recalled as tone examples (was 2).
    public static let lovedReplies = 1
}

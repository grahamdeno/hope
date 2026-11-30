import Foundation
import os
import LocalLLMClientLlama
import HopeCore

/// Runs the chat GGUF on the device with llama.cpp's C API (the copy LocalLLMClient ships).
/// One generation at a time.
///
/// Why not LocalLLMClient's chat client: its prompt cache appends the whole new prompt on top of
/// the old one whenever the new prompt isn't a pure extension of the last (a trimmed history, a new
/// summary, a removed photo line), so the context filled up and replies failed with "context size
/// exceeded". Here the cache keeps the longest common token prefix and drops the rest, prompts are
/// counted with the model's own tokenizer and chat template, and prompt + reply always fit.
actor LLMEngine {
    static let shared = LLMEngine()

    private var runner: ChatRunner?
    private var loadedURL: URL?
    private var loadedSettings: LoadSettings?
    private(set) var contextTokens: Int = LoadSettings.fullContext

    enum EngineError: LocalizedError {
        case noModel
        case loadFailed(String)
        case tooLong(prompt: Int, limit: Int)
        case decodeFailed

        var errorDescription: String? {
            switch self {
            case .noModel: "The model is not installed."
            case .loadFailed(let step): "The model failed to \(step)."
            case .tooLong(let prompt, let limit): "The conversation is too long to fit (\(prompt) of \(limit) tokens)."
            case .decodeFailed: "The model stopped while reading the conversation."
            }
        }
    }

    /// Loads (or reloads, when the file or settings changed) the model. Returns the context size.
    func prepare(modelURL: URL, sizeBytes: Int64, temperature: Float) async throws -> Int {
        if let loadedURL, loadedURL == modelURL, let loadedSettings, loadedSettings.temperature == temperature, runner != nil {
            return loadedSettings.contextTokens
        }
        runner = nil
        let available = UInt64(os_proc_available_memory())
        var settings = LoadSettings.make(availableMemory: available, modelBytes: sizeBytes, temperature: temperature)
        do {
            runner = try ChatRunner(url: modelURL, settings: settings)
        } catch where settings.contextTokens > LoadSettings.tightContext {
            // Not enough memory for the full context after all: try the smaller one.
            settings.contextTokens = LoadSettings.tightContext
            runner = try ChatRunner(url: modelURL, settings: settings)
        }
        loadedURL = modelURL
        loadedSettings = settings
        contextTokens = settings.contextTokens
        return settings.contextTokens
    }

    /// True when the KV cache already holds a prompt (her last chat turn), so a prompt that starts
    /// with the same text is read almost for free. False right after a (re)load.
    var isWarm: Bool { (runner?.cachedCount ?? 0) > 0 }

    func unload() {
        // A generation in progress keeps its own reference; memory is freed when it ends.
        runner = nil
        loadedURL = nil
        loadedSettings = nil
    }

    /// The exact token count of the templated prompt.
    func countTokens(_ messages: [PromptMessage]) throws -> Int {
        guard let runner else { throw EngineError.noModel }
        return runner.tokens(for: messages).count
    }

    /// Streams her reply, at most `maxTokens` long. The prompt is trimmed with the real tokenizer so
    /// prompt + reply fit the context; if it still can't be read, it's retried once trimmed tighter.
    /// Cancelling the consuming task stops generation.
    func stream(_ messages: [PromptMessage], maxTokens: Int = PromptFit.replyTokens, onToken: @Sendable (String) async -> Void) async throws {
        guard let runner else { throw EngineError.noModel }
        do {
            _ = try await generate(runner, messages, maxTokens: maxTokens, tighten: 0, onToken: onToken)
        } catch EngineError.tooLong, EngineError.decodeFailed {
            _ = try await generate(runner, messages, maxTokens: maxTokens, tighten: 512, onToken: onToken)
        }
    }

    /// A full reply in one piece, used for the summary, facts, photo descriptions and captions.
    func complete(_ messages: [PromptMessage], maxTokens: Int = 400) async throws -> String {
        guard let runner else { throw EngineError.noModel }
        let text: String
        do {
            text = try await generate(runner, messages, maxTokens: maxTokens, tighten: 0) { _ in }
        } catch EngineError.tooLong, EngineError.decodeFailed {
            text = try await generate(runner, messages, maxTokens: maxTokens, tighten: 512) { _ in }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns the whole reply as well as streaming it.
    private func generate(_ runner: ChatRunner, _ messages: [PromptMessage], maxTokens: Int, tighten: Int,
                          onToken: @Sendable (String) async -> Void) async throws -> String {
        let limit = PromptFit.promptLimit(contextTokens: runner.contextTokens, replyTokens: maxTokens) - tighten
        guard let fitted = PromptFit.fit(messages, limit: limit, count: { runner.tokens(for: $0).count }) else {
            throw EngineError.tooLong(prompt: runner.tokens(for: messages).count, limit: limit)
        }
        let prompt = runner.tokens(for: fitted)
        try runner.ingest(prompt)
        var produced = 0
        var pending: [UInt8] = []
        var whole = ""
        while produced < maxTokens, !Task.isCancelled {
            guard let piece = try runner.next() else { break }
            produced += 1
            pending.append(contentsOf: piece.map { UInt8(bitPattern: $0) })
            // Emit once the bytes form whole UTF-8 characters (an emoji can span several tokens).
            if let text = String(validating: pending, as: UTF8.self) ?? (pending.count > 16 ? String(decoding: pending, as: UTF8.self) : nil) {
                pending.removeAll()
                if !text.isEmpty {
                    whole += text
                    await onToken(text)
                }
            }
        }
        if !pending.isEmpty {
            let text = String(decoding: pending, as: UTF8.self)
            whole += text
            await onToken(text)
        }
        return whole
    }
}

/// The loaded model, its context, sampler and the tokens currently in the KV cache.
/// Used only from `LLMEngine`'s actor.
final class ChatRunner: @unchecked Sendable {
    let contextTokens: Int
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer?
    private let sampler: UnsafeMutablePointer<llama_sampler>
    private let template: String?
    private let batchSize: Int
    /// Exactly the tokens the KV cache holds, in order.
    private var cached: [llama_token] = []
    /// The last token sampled and not yet decoded.
    private var pendingToken: llama_token?
    var cachedCount: Int { cached.count }

    init(url: URL, settings: LoadSettings) throws {
        initializeLlama()
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = 999
        guard let model = llama_model_load_from_file(url.path(percentEncoded: false), modelParams) else {
            throw LLMEngine.EngineError.loadFailed("load")
        }
        var params = llama_context_default_params()
        params.n_ctx = UInt32(settings.contextTokens)
        params.n_batch = 512
        params.n_ubatch = 512
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let threads = Int32(cores > 4 ? min(8, cores - 2) : max(1, cores))
        params.n_threads = threads
        params.n_threads_batch = threads
        // 8-bit KV cache (needs flash attention): half the memory of f16, so 8192 tokens fit.
        params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        params.type_k = GGML_TYPE_Q8_0
        params.type_v = GGML_TYPE_Q8_0
        var made = llama_init_from_model(model, params)
        if made == nil {
            // Fall back to the default cache type at the same size.
            params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
            params.type_k = GGML_TYPE_F16
            params.type_v = GGML_TYPE_F16
            made = llama_init_from_model(model, params)
        }
        guard let context = made else {
            llama_model_free(model)
            throw LLMEngine.EngineError.loadFailed("make room for the conversation")
        }
        self.model = model
        self.context = context
        self.vocab = llama_model_get_vocab(model)
        self.contextTokens = Int(llama_n_ctx(context))
        self.batchSize = Int(params.n_batch)
        self.template = llama_model_chat_template(model, nil).map { String(cString: $0) }

        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        llama_sampler_chain_add(chain, llama_sampler_init_penalties(64, settings.repeatPenalty, 0, 0))
        llama_sampler_chain_add(chain, llama_sampler_init_top_k(40))
        llama_sampler_chain_add(chain, llama_sampler_init_top_p(settings.topP, 1))
        llama_sampler_chain_add(chain, llama_sampler_init_min_p(0.05, 1))
        llama_sampler_chain_add(chain, llama_sampler_init_temp(settings.temperature))
        llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))
        self.sampler = chain
    }

    deinit {
        llama_sampler_free(sampler)
        llama_free(context)
        llama_model_free(model)
    }

    // MARK: Template and tokens

    /// The prompt text in the model's own chat template, ending with the assistant header.
    func render(_ messages: [PromptMessage]) -> String {
        var owned: [UnsafeMutablePointer<CChar>] = []
        defer { owned.forEach { free($0) } }
        var chat: [llama_chat_message] = messages.map { message in
            let role = strdup(message.role.rawValue)!
            let content = strdup(message.content)!
            owned.append(role)
            owned.append(content)
            return llama_chat_message(role: UnsafePointer(role), content: UnsafePointer(content))
        }
        let total = messages.reduce(0) { $0 + $1.content.utf8.count } * 2 + 1024
        var buffer = [CChar](repeating: 0, count: total)
        func apply() -> Int {
            guard let template else { return -1 }
            return Int(llama_chat_apply_template(template, &chat, chat.count, true, &buffer, Int32(buffer.count)))
        }
        var length = apply()
        if length > buffer.count {
            buffer = [CChar](repeating: 0, count: length + 1)
            length = apply()
        }
        guard length > 0 else { return Self.llama3(messages) }
        let bytes = buffer.prefix(length).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Llama 3's template, used if the file's template isn't one llama.cpp knows.
    static func llama3(_ messages: [PromptMessage]) -> String {
        messages.map { "<|start_header_id|>\($0.role.rawValue)<|end_header_id|>\n\n\($0.content.trimmingCharacters(in: .whitespacesAndNewlines))<|eot_id|>" }
            .joined() + "<|start_header_id|>assistant<|end_header_id|>\n\n"
    }

    func tokenize(_ text: String) -> [llama_token] {
        let count = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(count) + 8)
        var n = llama_tokenize(vocab, text, count, &tokens, Int32(tokens.count), true, true)
        if n < 0 {
            tokens = [llama_token](repeating: 0, count: Int(-n))
            n = llama_tokenize(vocab, text, count, &tokens, Int32(tokens.count), true, true)
        }
        return Array(tokens.prefix(Int(max(0, n))))
    }

    func tokens(for messages: [PromptMessage]) -> [llama_token] {
        tokenize(render(messages))
    }

    // MARK: Generation

    /// Puts `prompt` in the KV cache, reusing the longest common prefix with what's already there.
    func ingest(_ prompt: [llama_token]) throws {
        guard !prompt.isEmpty, prompt.count < contextTokens else {
            throw LLMEngine.EngineError.tooLong(prompt: prompt.count, limit: contextTokens)
        }
        pendingToken = nil
        var common = 0
        while common < cached.count, common < prompt.count, cached[common] == prompt[common] { common += 1 }
        // The last prompt token is always decoded again so there are fresh logits to sample from.
        common = min(common, prompt.count - 1)
        let memory = llama_get_memory(context)
        if !llama_memory_seq_rm(memory, 0, llama_pos(common), -1) {
            llama_memory_clear(memory, true)
            common = 0
        }
        cached = Array(prompt.prefix(common))
        llama_sampler_reset(sampler)
        var start = common
        while start < prompt.count {
            let end = min(prompt.count, start + batchSize)
            // A cancelled request (a timeout, or Stop) stops between chunks; what was read stays cached.
            if Task.isCancelled { throw CancellationError() }
            var chunk = Array(prompt[start..<end])
            let result = chunk.withUnsafeMutableBufferPointer { buffer in
                llama_decode(context, llama_batch_get_one(buffer.baseAddress, Int32(buffer.count)))
            }
            guard result == 0 else {
                // The cache no longer matches `cached`: start clean next time.
                llama_memory_clear(memory, true)
                cached = []
                throw LLMEngine.EngineError.decodeFailed
            }
            cached.append(contentsOf: chunk)
            start = end
        }
    }

    /// Samples the next token, decodes it and returns its text bytes. Nil at the end of the reply
    /// or when the context is full.
    func next() throws -> [CChar]? {
        if let token = pendingToken {
            var t = token
            let result = withUnsafeMutablePointer(to: &t) { llama_decode(context, llama_batch_get_one($0, 1)) }
            pendingToken = nil
            guard result == 0 else { return nil }
            cached.append(token)
        }
        guard cached.count < contextTokens - 1 else { return nil }
        let token = llama_sampler_sample(sampler, context, -1)
        if llama_vocab_is_eog(vocab, token) { return nil }
        pendingToken = token
        var piece = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
        if n < 0 {
            piece = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
        }
        return Array(piece.prefix(Int(max(0, n))))
    }
}

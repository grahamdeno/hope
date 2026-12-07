import Foundation
#if canImport(os)
import os
#endif
import LocalLLMClientLlama
import HopeCore

/// How the last reply went: what had to be read, how long until the first word, and how fast the rest
/// came. Shown in Settings > Chat model and printed by the CI chat benchmark.
struct ReplyStats: Sendable, Equatable {
    var promptTokens = 0
    /// Prompt tokens already in the cache (not read again).
    var reusedTokens = 0
    var firstTokenSeconds: Double = 0
    var tokens = 0
    /// From the first token to the last.
    var generateSeconds: Double = 0
    var drafted = 0
    var accepted = 0
    var usedDraft = false

    var tokensPerSecond: Double { generateSeconds > 0 && tokens > 1 ? Double(tokens - 1) / generateSeconds : 0 }
    var acceptance: Double { drafted > 0 ? Double(accepted) / Double(drafted) : 0 }
}

/// Runs the chat GGUF on the device with llama.cpp's C API (the copy LocalLLMClient ships).
/// One generation at a time.
///
/// Why not LocalLLMClient's chat client: its prompt cache appends the whole new prompt on top of
/// the old one whenever the new prompt isn't a pure extension of the last (a trimmed history, a new
/// summary, a removed photo line), so the context filled up and replies failed with "context size
/// exceeded". Here the cache keeps the longest common token prefix and drops the rest, prompts are
/// counted with the model's own tokenizer and chat template, and prompt + reply always fit.
///
/// Faster replies (build 14): an optional 1B draft model from the same tokenizer family guesses a
/// few tokens at a time and the chat model checks them in one batch (`Speculative`), keeping only the
/// tokens its own sampler picks. The KV cache is 8-bit (q8_0).
actor LLMEngine {
    static let shared = LLMEngine(keepsPlace: true)

    /// Whether an unload saves where the chat was (`ChatPlace`) and the next load of the same model
    /// picks it up. The app's engine does; the CI benchmark's doesn't, so it keeps timing cold loads.
    let keepsPlace: Bool

    init(keepsPlace: Bool = false) {
        self.keepsPlace = keepsPlace
    }

    private var runner: ChatRunner?
    /// Whether the loaded model runs on the GPU. In the background it runs on the CPU (an iPhone app
    /// gets no GPU there), so a reply he left mid-way, or a photo request, keeps going.
    private var loadedOnGPU = true
    private var loadedURL: URL?
    private var loadedDraftURL: URL?
    private var loadedSettings: LoadSettings?
    private(set) var contextTokens: Int = LoadSettings.fullContext
    private(set) var lastStats: ReplyStats?
    /// How far the model has read the prompt of the reply being started, readable without waiting on
    /// the engine (which is busy doing the reading). The chat shows it under the typing dots.
    nonisolated let prefill = PrefillProgress()

    /// True while the app is in the background. The app sets it (`CIRender.inBackground`); the CI
    /// benchmark never does, so it always uses the GPU.
    nonisolated(unsafe) static var inBackground: @Sendable () -> Bool = { false }
    /// A line for the app's engine log when the model changes place. Nil in the benchmark.
    nonisolated(unsafe) static var note: (@Sendable (String) -> Void)?

    enum EngineError: LocalizedError {
        case noModel
        case loadFailed(String)
        case tooLong(prompt: Int, limit: Int)
        case decodeFailed
        case stepFailed

        var errorDescription: String? {
            switch self {
            case .noModel: "The model is not installed."
            case .loadFailed(let step): "The model failed to \(step)."
            case .tooLong(let prompt, let limit): "The conversation is too long to fit (\(prompt) of \(limit) tokens)."
            case .decodeFailed: "The model stopped while reading the conversation."
            case .stepFailed: "The model stopped mid-reply."
            }
        }
    }

    static var availableMemory: UInt64 {
        #if os(iOS)
        UInt64(os_proc_available_memory())
        #else
        0
        #endif
    }

    /// Loads (or reloads, when the file or settings changed) the model, and the draft model when one is
    /// given and both fit with the full context. Returns the context size.
    func prepare(modelURL: URL, sizeBytes: Int64, temperature: Float, draftURL: URL? = nil, draftBytes: Int64 = 0,
                 availableMemory: UInt64? = nil) async throws -> Int {
        let available = availableMemory ?? Self.availableMemory
        let wantDraft = draftURL.flatMap { url in
            // On the Mac benchmark there is no app memory limit to read (0): the draft is always tried.
            (available == 0 || Speculative.canUseDraft(availableMemory: available, modelBytes: sizeBytes, draftBytes: draftBytes)) ? url : nil
        }
        let gpu = !Self.inBackground()
        let draftWanted = gpu ? wantDraft : nil
        if let loadedURL, loadedURL == modelURL, let loadedSettings, loadedSettings.temperature == temperature, runner != nil,
           loadedDraftURL == draftWanted, loadedOnGPU == gpu {
            return loadedSettings.contextTokens
        }
        if runner != nil, loadedURL == modelURL, loadedOnGPU != gpu {
            Self.note?(gpu ? "chat model back on the GPU" : "chat model loading on the CPU (Hope is in the background)")
        }
        runner = nil
        var settings = LoadSettings.make(availableMemory: available, modelBytes: sizeBytes + (draftWanted == nil ? 0 : draftBytes), temperature: temperature)
        do {
            runner = try ChatRunner(url: modelURL, settings: settings, gpu: gpu)
        } catch where settings.contextTokens > LoadSettings.tightContext {
            // Not enough memory for the full context after all: try the smaller one.
            settings.contextTokens = LoadSettings.tightContext
            runner = try ChatRunner(url: modelURL, settings: settings, gpu: gpu)
        }
        loadedOnGPU = gpu
        loadedDraftURL = nil
        if let wantDraft = draftWanted, let runner {
            // A draft that can't load (or doesn't share the tokenizer) only means plain decoding.
            if let draft = try? DraftRunner(url: wantDraft, contextTokens: runner.contextTokens), draft.matches(runner) {
                runner.draft = draft
                loadedDraftURL = wantDraft
            }
        }
        loadedURL = modelURL
        loadedSettings = settings
        ModelProof.mark(.chatLoaded, modelURL.lastPathComponent)
        contextTokens = settings.contextTokens
        if keepsPlace, let runner {
            ChatPlace.restore(runner, key: ChatPlace.key(model: modelURL, settings: settings))
        }
        return settings.contextTokens
    }

    /// True when the draft model is loaded next to the chat model.
    var hasDraft: Bool { runner?.draft != nil }

    /// True when the KV cache already holds a prompt (her last chat turn), so a prompt that starts
    /// with the same text is read almost for free. False right after a (re)load.
    var isWarm: Bool { (runner?.cachedCount ?? 0) > 0 }

    func unload() {
        if keepsPlace, let runner, let loadedURL, let loadedSettings {
            ChatPlace.save(runner, key: ChatPlace.key(model: loadedURL, settings: loadedSettings))
        }
        // A generation in progress keeps its own reference; memory is freed when it ends.
        runner = nil
        loadedURL = nil
        loadedDraftURL = nil
        loadedSettings = nil
    }

    /// Loads the chat model once, then unloads it. The weights are not left in memory. What can
    /// survive is the system's file cache from that read. A reply still loads the model again.
    func warmUp(modelURL: URL, sizeBytes: Int64) async {
        _ = try? await prepare(modelURL: modelURL, sizeBytes: sizeBytes, temperature: 0.7)
        unload()
    }

    /// The exact token count of the templated prompt.
    func countTokens(_ messages: [PromptMessage]) throws -> Int {
        guard let runner else { throw EngineError.noModel }
        return runner.tokens(for: messages).count
    }

    /// The chance (0...1) that his message asks her for a photo, from the chat model's own next-token
    /// logits for "yes" and "no" (see `PhotoRequestClassifier`). Read in a small side context, so the
    /// chat's cached prompt is untouched. Nil when there's no model or it can't answer.
    func photoRequestProbability(message: String, herPrevious: String?) -> Double? {
        guard let runner else { return nil }
        return runner.yesProbability(PhotoRequestClassifier.prompt(message: message, herPrevious: herPrevious))
    }

    /// The chance her reply describes her own pose right now (`PoseIntent`), the same way.
    func poseProbability(reply: String) -> Double? {
        guard let runner else { return nil }
        return runner.yesProbability(PoseIntent.prompt(reply: reply))
    }

    /// Streams her reply, at most `maxTokens` long. The prompt is trimmed with the real tokenizer so
    /// prompt + reply fit the context; if it still can't be read, it's retried once trimmed tighter.
    /// Cancelling the consuming task stops generation.
    func stream(_ messages: [PromptMessage], maxTokens: Int = PromptFit.replyTokens, onToken: @Sendable (String) async -> Void) async throws {
        guard runner != nil else { throw EngineError.noModel }
        do {
            _ = try await generate(messages, maxTokens: maxTokens, tighten: 0, paced: true, onToken: onToken)
        } catch EngineError.tooLong, EngineError.decodeFailed {
            _ = try await generate(messages, maxTokens: maxTokens, tighten: 512, paced: true, onToken: onToken)
        }
    }

    /// A full reply in one piece, used for the summary, facts, photo descriptions and captions.
    /// `story`: a long story part, paced by heat the whole way (`StoryHeat`) so the phone stays cooler.
    func complete(_ messages: [PromptMessage], maxTokens: Int = 400, story: Bool = false) async throws -> String {
        guard runner != nil else { throw EngineError.noModel }
        let text: String
        do {
            text = try await generate(messages, maxTokens: maxTokens, tighten: 0, story: story) { _ in }
        } catch EngineError.tooLong, EngineError.decodeFailed {
            text = try await generate(messages, maxTokens: maxTokens, tighten: 512, story: story) { _ in }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns the whole reply as well as streaming it.
    /// Reloads the model on the CPU because Hope went to the background, and puts `resume` (the
    /// prompt and what she has written so far) back in its cache, so the reply carries on from the
    /// same word. The GPU copy is let go first: the two never sit in memory together.
    private func moveToCPU(resume: [llama_token]) throws -> ChatRunner {
        guard let loadedURL, let loadedSettings else { throw EngineError.noModel }
        Self.note?("chat model moved to the CPU mid-reply (Hope went to the background)")
        runner = nil
        loadedDraftURL = nil
        let fresh = try ChatRunner(url: loadedURL, settings: loadedSettings, gpu: false)
        runner = fresh
        loadedOnGPU = false
        if !resume.isEmpty { try fresh.ingest(resume) }
        return fresh
    }

    private func generate(_ messages: [PromptMessage], maxTokens: Int, tighten: Int,
                          paced: Bool = false, story: Bool = false,
                          onToken: @Sendable (String) async -> Void) async throws -> String {
        // Implicitly unwrapped so the GPU copy can be let go before the CPU copy loads (moveToCPU).
        var runner: ChatRunner! = self.runner
        guard runner != nil else { throw EngineError.noModel }
        // Never beside her voice: wait while speech is being made (VoiceGate).
        if VoiceGate.shared.enterHeavy() { await VoiceGate.shared.waitForVoice("her reply") }
        defer { VoiceGate.shared.endHeavy() }
        // Heat backoff for chat replies (ChatHeat): on a hot phone no draft model, a shorter reply and a
        // short rest between tokens. The draft is only set aside for this reply; it re-reads the prompt
        // (its own common prefix) the next time it is used.
        let heat = Self.heatNow()
        var plan = paced ? ChatHeat.plan(heat) : ChatHeat.plan(.nominal)
        let maxTokens = paced ? ChatHeat.replyTokens(maxTokens, heat: heat) : maxTokens
        var storyPlan = StoryHeat.plan(heat)
        var lastRestAt = 0
        let parkedDraft = (plan.useDraft && (!story || storyPlan.useDraft)) ? nil : runner.draft
        if parkedDraft != nil { runner.draft = nil }
        // Weak: a GPU copy replaced mid-reply is freed at once, not kept alive by this.
        weak var parkedOn: ChatRunner? = runner
        defer { if let parkedDraft, let parkedOn, parkedOn.draft == nil { parkedOn.draft = parkedDraft } }
        let started = Date()
        let limit = PromptFit.promptLimit(contextTokens: runner.contextTokens, replyTokens: maxTokens) - tighten
        guard let fitted = PromptFit.fit(messages, limit: limit, count: { runner.tokens(for: $0).count }) else {
            throw EngineError.tooLong(prompt: runner.tokens(for: messages).count, limit: limit)
        }
        let prompt = runner.tokens(for: fitted)
        var stats = ReplyStats()
        stats.promptTokens = prompt.count
        if runner.onGPU, Self.inBackground() { runner = nil; runner = try moveToCPU(resume: []) }
        do {
            stats.reusedTokens = try runner.ingest(prompt, progress: prefill)
        } catch EngineError.decodeFailed where runner.onGPU && Self.inBackground() {
            // He left while she was reading the conversation: read it again on the CPU.
            runner = nil
            runner = try moveToCPU(resume: [])
            stats.reusedTokens = try runner.ingest(prompt, progress: prefill)
        }
        if paced {
            // Each reply should read only what's new since the last one (the rest is reused from the cache).
            Self.note?("reply read \(prompt.count - stats.reusedTokens) new tokens, reused \(stats.reusedTokens) of \(prompt.count) from the cache, heat \(heat)")
        }
        stats.usedDraft = runner.draft != nil
        runner.resetDraftCounts()
        var produced = 0
        var pending: [UInt8] = []
        var whole = ""
        var firstAt: Date?
        generation: while produced < maxTokens, !Task.isCancelled {
            if runner.onGPU, Self.inBackground() {
                let resume = runner.resumeTokens
                runner = nil
                runner = try moveToCPU(resume: resume)
            }
            let next: [[CChar]]?
            do {
                next = try runner.nextPieces(limit: maxTokens - produced)
            } catch EngineError.stepFailed {
                // A GPU step refused because Hope just went to the background: carry on on the CPU.
                // Anywhere else a failed step ends the reply where it is, as before.
                guard runner.onGPU, Self.inBackground() else { break }
                let resume = runner.resumeTokens
                runner = nil
                runner = try moveToCPU(resume: resume)
                continue
            }
            guard let pieces = next else { break }
            for piece in pieces {
                if firstAt == nil {
                    firstAt = Date()
                    stats.firstTokenSeconds = firstAt!.timeIntervalSince(started)
                }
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
                if produced >= maxTokens || Task.isCancelled { break generation }
            }
            if plan.tokenPause > 0 { try? await Task.sleep(for: .seconds(plan.tokenPause)) }
            if paced, ChatHeat.restDue(produced: produced, lastRestAt: lastRestAt, plan: plan) {
                // A warm phone: a short GPU rest per chunk, then the heat is read again, so the pacing
                // eases off as it cools and firms up as it warms (the draft and cap stay as set at the start).
                lastRestAt = produced
                try? await Task.sleep(for: .seconds(plan.chunkRest))
                let now = ChatHeat.plan(Self.heatNow())
                plan.tokenPause = now.tokenPause
                plan.chunkTokens = now.chunkTokens
                plan.chunkRest = now.chunkRest
            }
            if story {
                // Paced by the heat right now: a short rest after each step, a longer one per chunk.
                if storyPlan.tokenPause > 0 { try? await Task.sleep(for: .seconds(storyPlan.tokenPause)) }
                if StoryHeat.restDue(produced: produced, lastRestAt: lastRestAt, plan: storyPlan) {
                    lastRestAt = produced
                    try? await Task.sleep(for: .seconds(storyPlan.chunkRest))
                    storyPlan = StoryHeat.plan(Self.heatNow())
                }
            }
        }
        if !pending.isEmpty {
            let text = String(decoding: pending, as: UTF8.self)
            whole += text
            await onToken(text)
        }
        stats.tokens = produced
        stats.generateSeconds = firstAt.map { Date().timeIntervalSince($0) } ?? 0
        stats.drafted = runner.draftedCount
        stats.accepted = runner.acceptedCount
        lastStats = stats
        if produced > 0, let loadedURL { ModelProof.mark(.chatReplied, loadedURL.lastPathComponent) }
        return whole
    }
}

extension LLMEngine {
    /// The phone's thermal state, read without the main actor.
    nonisolated static func heatNow() -> ModelUpdates.Heat {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .serious
        }
    }
}

/// Fills a llama_batch with `tokens` at positions `from...`, sequence 0, asking for logits where
/// `logits(i)` is true.
private func fillBatch(_ batch: inout llama_batch, _ tokens: [llama_token], from position: Int, logits: (Int) -> Bool) {
    batch.n_tokens = Int32(tokens.count)
    for (i, token) in tokens.enumerated() {
        batch.token[i] = token
        batch.pos[i] = llama_pos(position + i)
        batch.n_seq_id[i] = 1
        batch.seq_id[i]![0] = 0
        batch.logits[i] = logits(i) ? 1 : 0
    }
}

/// The loaded model, its context, sampler and the tokens currently in the KV cache.
/// Used only from `LLMEngine`'s actor.
final class ChatRunner: @unchecked Sendable {
    let contextTokens: Int
    private let model: OpaquePointer
    private let context: OpaquePointer
    let vocab: OpaquePointer?
    private let sampler: UnsafeMutablePointer<llama_sampler>
    private let template: String?
    private let batchSize: Int
    /// Exactly the tokens the KV cache holds, in order.
    private var cached: [llama_token] = []
    /// The last token sampled and not yet decoded.
    private var pendingToken: llama_token?
    var cachedCount: Int { cached.count }
    /// What the cache holds plus the token picked and not yet decoded: enough to carry a reply on
    /// in another copy of the model from exactly this point.
    var resumeTokens: [llama_token] { cached + (pendingToken.map { [$0] } ?? []) }
    /// The draft model, when it's loaded (faster replies).
    var draft: DraftRunner?
    private(set) var draftedCount = 0
    private(set) var acceptedCount = 0
    /// A small side context on the same weights for yes/no questions, made the first time it's needed.
    private var sideContext: OpaquePointer?
    private var verifyBatch: llama_batch?

    /// True when the layers run on the GPU (Metal); false for the CPU-only copy used in the background.
    let onGPU: Bool

    init(url: URL, settings: LoadSettings, gpu: Bool = true) throws {
        initializeLlama()
        onGPU = gpu
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = gpu ? 999 : 0
        guard let model = llama_model_load_from_file(url.path(percentEncoded: false), modelParams) else {
            throw LLMEngine.EngineError.loadFailed("load")
        }
        var params = llama_context_default_params()
        params.n_ctx = UInt32(settings.contextTokens)
        params.n_batch = 512
        params.n_ubatch = 512
        let threads = Self.threads
        params.n_threads = threads
        params.n_threads_batch = threads
        // 8-bit KV cache (needs flash attention): half the memory of f16, so 8192 tokens fit.
        params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        params.type_k = Self.kvType
        params.type_v = Self.kvType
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

    /// The CI benchmark compares against the f16 cache; the app always asks for q8_0.
    nonisolated(unsafe) static var kvType: ggml_type = GGML_TYPE_Q8_0

    static var threads: Int32 {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        return Int32(cores > 4 ? min(8, cores - 2) : max(1, cores))
    }

    deinit {
        draft = nil
        if let batch = verifyBatch { llama_batch_free(batch) }
        if let sideContext { llama_free(sideContext) }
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
    /// Returns how many tokens were reused.
    @discardableResult
    func ingest(_ prompt: [llama_token], progress: PrefillProgress? = nil) throws -> Int {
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
        progress?.begin(total: prompt.count, done: common)
        defer { progress?.clear() }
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
            progress?.advance(to: end)
        }
        // The draft reads the same prompt (it keeps its own common prefix too). If it can't, it's
        // dropped for this reply and the chat model carries on alone.
        if let draft, !draft.sync(to: prompt) { self.draft = nil }
        return common
    }

    /// Writes the KV cache and the tokens it holds to `path`. False if there is nothing to save or it failed.
    func saveState(to path: String) -> Bool {
        guard !cached.isEmpty else { return false }
        let written = cached.withUnsafeBufferPointer { buffer in
            llama_state_seq_save_file(context, path, 0, buffer.baseAddress, buffer.count)
        }
        return written > 0
    }

    /// Reads a cache saved by `saveState` into this (empty) context. False if it doesn't fit or failed,
    /// and then the context is left empty, the same as a fresh load.
    func loadState(from path: String) -> Bool {
        var tokens = [llama_token](repeating: 0, count: contextTokens)
        var count = 0
        let read = tokens.withUnsafeMutableBufferPointer { buffer in
            llama_state_seq_load_file(context, path, 0, buffer.baseAddress, buffer.count, &count)
        }
        guard read > 0, count > 0, count < contextTokens else {
            llama_memory_clear(llama_get_memory(context), true)
            cached = []
            return false
        }
        cached = Array(tokens.prefix(count))
        pendingToken = nil
        return true
    }

    func resetDraftCounts() {
        draftedCount = 0
        acceptedCount = 0
    }

    private func piece(_ token: llama_token) -> [CChar] {
        var piece = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
        if n < 0 {
            piece = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
        }
        return Array(piece.prefix(Int(max(0, n))))
    }

    /// The next token's text, or several tokens' when the draft's guesses were right. Nil at the end of
    /// the reply or when the context is full.
    func nextPieces(limit: Int) throws -> [[CChar]]? {
        if let draft, let last = pendingToken, limit > 1 {
            return try speculate(draft: draft, last: last, limit: limit)
        }
        return try next().map { [$0] }
    }

    /// Samples the next token, decodes it and returns its text bytes. Nil at the end of the reply
    /// or when the context is full.
    func next() throws -> [CChar]? {
        if let token = pendingToken {
            var t = token
            let result = withUnsafeMutablePointer(to: &t) { llama_decode(context, llama_batch_get_one($0, 1)) }
            guard result == 0 else {
                // Kept pending, so `resumeTokens` still ends with it for another copy to decode.
                llama_memory_seq_rm(llama_get_memory(context), 0, llama_pos(cached.count), -1)
                throw LLMEngine.EngineError.stepFailed
            }
            pendingToken = nil
            cached.append(token)
        }
        guard cached.count < contextTokens - 1 else { return nil }
        let token = llama_sampler_sample(sampler, context, -1)
        if llama_vocab_is_eog(vocab, token) { return nil }
        pendingToken = token
        return piece(token)
    }

    /// One round of speculative decoding: the draft guesses up to `Speculative.draftTokens` tokens
    /// after `last`; the chat model decodes `last` and the guesses in one batch and samples each
    /// position with its own sampler, keeping guesses while they match what it picks.
    private func speculate(draft: DraftRunner, last: llama_token, limit: Int) throws -> [[CChar]]? {
        let room = contextTokens - 2 - cached.count
        let k = min(Speculative.draftTokens, limit - 1, room - 1)
        guard k > 0 else { return try next().map { [$0] } }
        let guesses = draft.guesses(after: cached + [last], count: k)
        if guesses.isEmpty { return try next().map { [$0] } }
        if verifyBatch == nil { verifyBatch = llama_batch_init(Int32(Speculative.draftTokens + 1), 0, 1) }
        let start = cached.count
        fillBatch(&verifyBatch!, [last] + guesses, from: start) { _ in true }
        guard llama_decode(context, verifyBatch!) == 0 else {
            // Back to plain decoding for the rest of this reply.
            llama_memory_seq_rm(llama_get_memory(context), 0, llama_pos(start), -1)
            self.draft = nil
            return try next().map { [$0] }
        }
        let (tokens, accepted) = Speculative.verify(drafted: guesses) { i -> llama_token? in
            let token = llama_sampler_sample(sampler, context, Int32(i))
            return llama_vocab_is_eog(vocab, token) ? nil : token
        }
        draftedCount += guesses.count
        acceptedCount += accepted
        // Keep `last` and the accepted guesses in the cache; drop the rest.
        cached.append(last)
        cached.append(contentsOf: guesses.prefix(accepted))
        llama_memory_seq_rm(llama_get_memory(context), 0, llama_pos(cached.count), -1)
        // The model's own pick where it disagreed (or after all of them) is decoded next round.
        pendingToken = tokens.count > accepted ? tokens[accepted] : nil
        let out = tokens.map(piece)
        if out.isEmpty { return nil }
        return out
    }

    // MARK: Yes / no

    /// P(yes) for a yes/no question, from the logits of the first answer token. Uses a 1024-token side
    /// context on the same weights, so the chat's KV cache is left alone.
    func yesProbability(_ messages: [PromptMessage]) -> Double? {
        if sideContext == nil {
            // A second context costs its own cache and compute buffers next to the 8B model. Only made
            // when there's clear room; otherwise the keywords decide (build 14 could run the phone out
            // of memory here, and then she never answered).
            let available = LLMEngine.availableMemory
            guard available == 0 || available > 900 << 20 else { return nil }
            var params = llama_context_default_params()
            params.n_ctx = 640
            params.n_batch = 128
            params.n_ubatch = 128
            params.n_threads = Self.threads
            params.n_threads_batch = Self.threads
            params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
            params.type_k = GGML_TYPE_Q8_0
            params.type_v = GGML_TYPE_Q8_0
            sideContext = llama_init_from_model(model, params)
        }
        guard let side = sideContext else { return nil }
        let tokens = tokens(for: messages)
        guard !tokens.isEmpty, tokens.count < 600 else { return nil }
        llama_memory_clear(llama_get_memory(side), true)
        var start = 0
        while start < tokens.count {
            let end = min(tokens.count, start + 128)
            var chunk = Array(tokens[start..<end])
            let ok = chunk.withUnsafeMutableBufferPointer { llama_decode(side, llama_batch_get_one($0.baseAddress, Int32($0.count))) } == 0
            guard ok else { return nil }
            start = end
        }
        guard let logits = llama_get_logits_ith(side, -1) else { return nil }
        func ids(_ words: [String]) -> [llama_token] {
            Array(Set(words.compactMap { word -> llama_token? in
                let t = tokenize(word, special: false)
                return t.count == 1 ? t[0] : nil
            }))
        }
        let yes = ids(PhotoRequestClassifier.yesWords).map { logits[Int($0)] }
        let no = ids(PhotoRequestClassifier.noWords).map { logits[Int($0)] }
        return PhotoRequestClassifier.probability(yesLogits: yes, noLogits: no)
    }

    func tokenize(_ text: String, special: Bool) -> [llama_token] {
        let count = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(count) + 8)
        var n = llama_tokenize(vocab, text, count, &tokens, Int32(tokens.count), special, special)
        if n < 0 {
            tokens = [llama_token](repeating: 0, count: Int(-n))
            n = llama_tokenize(vocab, text, count, &tokens, Int32(tokens.count), special, special)
        }
        return Array(tokens.prefix(Int(max(0, n))))
    }
}

/// The 1B draft model: its own context and greedy sampler, and the tokens its cache holds.
final class DraftRunner: @unchecked Sendable {
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer?
    private let sampler: UnsafeMutablePointer<llama_sampler>
    private var cached: [llama_token] = []
    private let contextTokens: Int

    init(url: URL, contextTokens: Int) throws {
        initializeLlama()
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = 999
        guard let model = llama_model_load_from_file(url.path(percentEncoded: false), modelParams) else {
            throw LLMEngine.EngineError.loadFailed("load the draft model")
        }
        var params = llama_context_default_params()
        params.n_ctx = UInt32(contextTokens)
        params.n_batch = 512
        params.n_ubatch = 512
        params.n_threads = ChatRunner.threads
        params.n_threads_batch = ChatRunner.threads
        params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        params.type_k = GGML_TYPE_Q8_0
        params.type_v = GGML_TYPE_Q8_0
        guard let context = llama_init_from_model(model, params) else {
            llama_model_free(model)
            throw LLMEngine.EngineError.loadFailed("make room for the draft model")
        }
        self.model = model
        self.context = context
        self.vocab = llama_model_get_vocab(model)
        self.contextTokens = Int(llama_n_ctx(context))
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        self.sampler = chain
    }

    deinit {
        llama_sampler_free(sampler)
        llama_free(context)
        llama_model_free(model)
    }

    /// Same vocabulary as the chat model (size and the first and last tokens' text).
    func matches(_ chat: ChatRunner) -> Bool {
        guard let mine = vocab, let theirs = chat.vocab else { return false }
        let n = llama_vocab_n_tokens(mine)
        guard n == llama_vocab_n_tokens(theirs), n > 0 else { return false }
        func text(_ v: OpaquePointer, _ t: llama_token) -> String { llama_vocab_get_text(v, t).map { String(cString: $0) } ?? "" }
        for t in [0, 1000, n / 2, n - 1] where text(mine, t) != text(theirs, t) { return false }
        return llama_vocab_bos(mine) == llama_vocab_bos(theirs) && llama_vocab_eos(mine) == llama_vocab_eos(theirs)
    }

    /// Makes the cache hold exactly `tokens` (common prefix kept, the rest decoded), leaving fresh
    /// logits for the last one. False when it can't.
    @discardableResult
    func sync(to tokens: [llama_token]) -> Bool {
        guard !tokens.isEmpty, tokens.count < contextTokens - Speculative.draftTokens - 2 else { return false }
        var common = 0
        while common < cached.count, common < tokens.count, cached[common] == tokens[common] { common += 1 }
        common = min(common, tokens.count - 1)
        let memory = llama_get_memory(context)
        if !llama_memory_seq_rm(memory, 0, llama_pos(common), -1) {
            llama_memory_clear(memory, true)
            common = 0
        }
        cached = Array(tokens.prefix(common))
        var start = common
        while start < tokens.count {
            let end = min(tokens.count, start + 128)
            var chunk = Array(tokens[start..<end])
            let ok = chunk.withUnsafeMutableBufferPointer { llama_decode(context, llama_batch_get_one($0.baseAddress, Int32($0.count))) } == 0
            guard ok else {
                llama_memory_clear(memory, true)
                cached = []
                return false
            }
            cached.append(contentsOf: chunk)
            start = end
        }
        return true
    }

    /// Up to `count` greedy guesses after `tokens`. Stops early at the end of a reply.
    func guesses(after tokens: [llama_token], count: Int) -> [llama_token] {
        guard sync(to: tokens) else { return [] }
        var out: [llama_token] = []
        for i in 0..<count {
            let token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            out.append(token)
            guard i < count - 1 else { break }
            var t = token
            let ok = withUnsafeMutablePointer(to: &t) { llama_decode(context, llama_batch_get_one($0, 1)) } == 0
            guard ok else { break }
            cached.append(token)
        }
        return out
    }
}

/// Keeps her place in the conversation across a picture (change 4 of the loading and heat review).
///
/// Only one model is in memory at a time, so a picture unloads the chat model and the next reply
/// loads it again with an empty cache, and the GPU reads the whole conversation again. That is
/// slow and makes the phone warmer. Instead, an unload writes the chat model's cache to one file,
/// and the next load of the same model, at the same settings, reads it back and deletes it. The
/// usual common-prefix check in `ingest` then reuses what still matches.
///
/// The file holds the conversation in the model's internal form, so it lives in Library/Caches
/// (never backed up, removed by Clear caches) with complete file protection, and is deleted as
/// soon as it has been read. If anything doesn't match or fails, the chat just reads the
/// conversation again as before.
enum ChatPlace {
    private static let keyName = "chatPlaceKey"

    static var url: URL { URL.cachesDirectory.appending(path: "chat-place.bin") }

    static func key(model: URL, settings: LoadSettings) -> String {
        "\(model.lastPathComponent)|\(settings.contextTokens)|\(ChatRunner.kvType.rawValue)"
    }

    static func save(_ runner: ChatRunner, key: String) {
        discard()
        guard runner.saveState(to: url.path(percentEncoded: false)) else {
            discard()
            return
        }
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path(percentEncoded: false))
        UserDefaults.standard.set(key, forKey: keyName)
    }

    static func restore(_ runner: ChatRunner, key: String) {
        defer { discard() }
        guard UserDefaults.standard.string(forKey: keyName) == key,
              FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
        _ = runner.loadState(from: url.path(percentEncoded: false))
    }

    static func discard() {
        try? FileManager.default.removeItem(at: url)
        UserDefaults.standard.removeObject(forKey: keyName)
    }
}

import Foundation
import ImageIO
import CoreGraphics
import os
import LocalLLMClientLlama
import HopeCore

/// The last few lines llama.cpp's multimodal layer logged, so a failure can say why.
private let visionLog = OSAllocatedUnfairLock(initialState: [String]())

private func noteVisionLog(_ line: String) {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    visionLog.withLock { lines in
        lines.append(trimmed)
        if lines.count > 40 { lines.removeFirst(lines.count - 40) }
    }
}

/// Looks at one photo with the vision model and describes it, then unloads at once.
/// The caller unloads the chat and image models first, so only one model is ever in memory.
///
/// This talks to llama.cpp's C API directly instead of LocalLLMClient's multimodal wrapper:
/// the wrapper hands mtmd_tokenize a C string that has already been freed, which is what made
/// "Failed to tokenize bitmap" on device. Here every buffer outlives the call that reads it,
/// the photo is normalised to 8-bit sRGB at Gemma 3's size first, and each failure names its step.
actor VisionEngine {
    static let shared = VisionEngine()

    enum VisionError: LocalizedError {
        case unreadablePhoto
        case step(String, detail: String)

        var errorDescription: String? {
            switch self {
            case .unreadablePhoto:
                "That photo could not be read."
            case .step(let step, let detail):
                detail.isEmpty ? "The vision model failed to \(step)." : "The vision model failed to \(step) (\(detail))."
            }
        }
    }

    static let maxOutputTokens = 700

    typealias RGB = (bytes: [UInt8], width: Int, height: Int)

    /// One question for the vision model: one or more photos and what to say about them.
    struct Job: Sendable {
        var photos: [URL]
        var instruction: String
        /// Most tokens the answer may use (the adult check needs one short line).
        var maxTokens: Int = VisionEngine.maxOutputTokens
    }

    func describe(photo: URL, model: URL, projector: URL, instruction: String = VisionPrompt.instruction) async throws -> String {
        let answers = try await run([Job(photos: [photo], instruction: instruction)], model: model, projector: projector)
        guard let first = answers.first else { throw VisionError.step("write a description", detail: "") }
        return try first.get()
    }

    /// Loads the vision model and frees it. Nothing stays loaded. The read can stay in the file cache.
    func warmUp(model: URL, projector: URL) async {
        _ = try? await run([], model: model, projector: projector)
    }

    /// One run at a time (build 30): two callers never load the vision model at once.
    private let gate = SerialGate()

    /// Set when the caller is cancelled; the run checks it before each step and between tokens.
    final class StopFlag: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock(initialState: false)
        func stop() { lock.withLock { $0 = true } }
        var isStopped: Bool { lock.withLock { $0 } }
        func check() throws { if isStopped { throw CancellationError() } }
    }

    /// Runs several jobs with one model load. A job that fails gives its own error; the rest still run.
    /// Cancelling the caller stops the run at its next step or token (build 30; it used to run on).
    func run(_ jobs: [Job], model: URL, projector: URL) async throws -> [Result<String, Error>] {
        let inputs: [[RGB]] = try jobs.map { job in try job.photos.map(Self.loadRGB) }
        let instructions = jobs.map(\.instruction)
        let limits = jobs.map(\.maxTokens)
        return try await gate.run {
            let flag = StopFlag()
            let work = Task.detached(priority: .userInitiated) {
                try Self.run(inputs: inputs, instructions: instructions, limits: limits, model: model, projector: projector, stop: flag)
            }
            // The gate is held until the run has really ended, so the next load never overlaps it.
            return try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                flag.stop()
            }
        }
    }

    /// Reads the file with ImageIO (respecting orientation, at most Gemma's size), then redraws it as plain RGB.
    private static func loadRGB(_ url: URL) throws -> RGB {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: VisionImage.gemmaSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let image = VisionImage.normalize(thumb),
              let rgb = VisionImage.rgbBytes(image)
        else { throw VisionError.unreadablePhoto }
        return rgb
    }

    private static func lastLog() -> String {
        visionLog.withLock { lines in
            lines.last { $0.lowercased().contains("error") || $0.lowercased().contains("fail") } ?? lines.last ?? ""
        }
    }

    private static func fail(_ step: String, code: Int32? = nil) -> VisionError {
        var detail = lastLog()
        if let code { detail = detail.isEmpty ? "code \(code)" : "code \(code): \(detail)" }
        if detail.count > 160 { detail = String(detail.prefix(160)) + "…" }
        return .step(step, detail: detail)
    }

    private static func run(inputs: [[RGB]], instructions: [String], limits: [Int], model modelURL: URL, projector: URL, stop: StopFlag) throws -> [Result<String, Error>] {
        try stop.check()
        initializeLlama()
        visionLog.withLock { $0.removeAll() }
        let callback: ggml_log_callback = { _, text, _ in
            if let text { noteVisionLog(String(cString: text)) }
        }
        mtmd_helper_log_set(callback, nil)
        llama_log_set(callback, nil)
        // Back to LocalLLMClient's quiet default when done.
        defer { setLlamaVerbose(false) }

        // iPhones give no GPU in the background (iOS refuses Metal work there): a look that runs while
        // Hope is in the background (her overnight good-morning photo's adult check) runs on the CPU.
        let gpu = !LLMEngine.inBackground()
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = gpu ? 999 : 0
        guard let model = llama_model_load_from_file(modelURL.path(percentEncoded: false), modelParams) else {
            throw fail("load the model")
        }
        defer { llama_model_free(model) }
        try stop.check()

        var contextParams = llama_context_default_params()
        contextParams.n_ctx = UInt32(VisionCatalog.contextTokens)
        contextParams.n_batch = 512
        contextParams.n_ubatch = 512
        let threads = Int32(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount - 2)))
        contextParams.n_threads = threads
        contextParams.n_threads_batch = threads
        guard let context = llama_init_from_model(model, contextParams) else {
            throw fail("create its context")
        }
        defer { llama_free(context) }

        var mtmdParams = mtmd_context_params_default()
        mtmdParams.use_gpu = gpu
        mtmdParams.print_timings = false
        mtmdParams.n_threads = threads
        mtmdParams.warmup = false
        guard let mtmd = mtmd_init_from_file(projector.path(percentEncoded: false), model, mtmdParams) else {
            throw fail("load the image projector")
        }
        defer { mtmd_free(mtmd) }
        guard mtmd_support_vision(mtmd) else { throw fail("find vision support in the projector") }
        try stop.check()

        let vocab = llama_model_get_vocab(model)
        let batch = Int32(contextParams.n_batch)
        return zip(zip(inputs, instructions), limits).map { pair, limit in
            let (images, instruction) = pair
            return Result {
                try stop.check()
                llama_memory_clear(llama_get_memory(context), true)
                return try answer(images: images, instruction: instruction, mtmd: mtmd, context: context, vocab: vocab, batch: batch,
                                  limit: limit, stop: stop)
            }
        }
    }

    private static func answer(images: [RGB], instruction: String, mtmd: OpaquePointer, context: OpaquePointer, vocab: OpaquePointer?, batch: Int32,
                               limit: Int = maxOutputTokens, stop: StopFlag) throws -> String {
        visionLog.withLock { $0.removeAll() }
        // Bitmaps: mtmd copies the bytes, but keep the arrays alive across the call anyway.
        var bitmaps: [OpaquePointer?] = []
        defer { for bitmap in bitmaps { mtmd_bitmap_free(bitmap) } }
        for rgb in images {
            let bitmap: OpaquePointer? = rgb.bytes.withUnsafeBufferPointer { buffer in
                mtmd_bitmap_init(UInt32(rgb.width), UInt32(rgb.height), buffer.baseAddress)
            }
            guard let bitmap else { throw fail("read the photo's pixels") }
            bitmaps.append(bitmap)
        }

        guard let chunks = mtmd_input_chunks_init() else { throw fail("prepare its input") }
        defer { mtmd_input_chunks_free(chunks) }

        let marker = String(cString: mtmd_default_marker())
        let prompt = VisionPrompt.gemmaPrompt(instruction: instruction, marker: marker, count: images.count)
        // strdup: the pointer stays valid until the explicit free after tokenizing.
        guard let promptC = strdup(prompt) else { throw fail("prepare its input") }
        defer { free(promptC) }
        var text = mtmd_input_text(text: UnsafePointer(promptC), add_special: true, parse_special: true)
        let count = bitmaps.count
        let tokenized = bitmaps.withUnsafeMutableBufferPointer { list in
            mtmd_tokenize(mtmd, chunks, &text, list.baseAddress, count)
        }
        guard tokenized == 0 else {
            throw fail(tokenized == 1 ? "match the photo to its prompt" : "preprocess the photo", code: tokenized)
        }

        try stop.check()
        var past: llama_pos = 0
        let evaluated = mtmd_helper_eval_chunks(mtmd, context, chunks, 0, 0, batch, true, &past)
        guard evaluated == 0 else { throw fail("read the photo", code: evaluated) }

        let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(sampler, llama_sampler_init_penalties(64, 1.1, 0, 0))
        llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.9, 1))
        llama_sampler_chain_add(sampler, llama_sampler_init_temp(VisionCatalog.temperature))
        llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))
        defer { llama_sampler_free(sampler) }

        var output = [CChar]()
        var piece = [CChar](repeating: 0, count: 256)
        for _ in 0..<max(1, min(limit, maxOutputTokens)) {
            // Stopped by the caller (a time limit, Stop or Cancel): end now (build 30).
            try stop.check()
            if Int(past) >= VisionCatalog.contextTokens - 1 { break }
            var token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            let n = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            if n > 0 { output.append(contentsOf: piece.prefix(Int(n))) }
            let decoded = withUnsafeMutablePointer(to: &token) { pointer in
                llama_decode(context, llama_batch_get_one(pointer, 1))
            }
            guard decoded == 0 else { break }
            past += 1
        }
        output.append(0)
        let description = String(cString: output).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty else { throw fail("write a description") }
        return description
    }
}

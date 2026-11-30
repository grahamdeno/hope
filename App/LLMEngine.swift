import Foundation
import os
import LocalLLMClient
import LocalLLMClientLlama
import HopeCore

/// Runs the GGUF on the device with llama.cpp. One generation at a time.
actor LLMEngine {
    static let shared = LLMEngine()

    private var client: LlamaClient?
    private var loadedURL: URL?
    private var loadedSettings: LoadSettings?
    private(set) var contextTokens: Int = LoadSettings.fullContext

    enum EngineError: LocalizedError {
        case noModel
        var errorDescription: String? { "The model is not installed." }
    }

    /// Loads (or reloads, when the file or settings changed) the model.
    func prepare(modelURL: URL, sizeBytes: Int64, temperature: Float) async throws -> Int {
        if let loadedURL, loadedURL == modelURL, let loadedSettings, loadedSettings.temperature == temperature, client != nil {
            return loadedSettings.contextTokens
        }
        client = nil
        let available = UInt64(os_proc_available_memory())
        let settings = LoadSettings.make(availableMemory: available, modelBytes: sizeBytes, temperature: temperature)
        let parameter = LlamaClient.Parameter(
            context: settings.contextTokens,
            temperature: settings.temperature,
            topP: settings.topP,
            penaltyRepeat: settings.repeatPenalty
        )
        // No message processor is passed, so the chat template comes from the GGUF file.
        client = try await LocalLLMClient.llama(url: modelURL, parameter: parameter)
        loadedURL = modelURL
        loadedSettings = settings
        contextTokens = settings.contextTokens
        return settings.contextTokens
    }

    func unload() {
        client = nil
        loadedURL = nil
        loadedSettings = nil
    }

    private static func input(_ messages: [PromptMessage]) -> LLMInput {
        .chat(messages.map { message in
            switch message.role {
            case .system: .system(message.content)
            case .user: .user(message.content)
            case .assistant: .assistant(message.content)
            }
        })
    }

    /// Streams her reply. Cancelling the consuming task stops generation.
    func stream(_ messages: [PromptMessage], onToken: @Sendable (String) async -> Void) async throws {
        guard let client else { throw EngineError.noModel }
        let generator = try await client.textStream(from: Self.input(messages))
        for try await token in generator {
            if Task.isCancelled { break }
            await onToken(token)
        }
    }

    /// A full reply in one piece, used for the summary and fact updates.
    func complete(_ messages: [PromptMessage]) async throws -> String {
        guard let client else { throw EngineError.noModel }
        var text = ""
        for try await token in try await client.textStream(from: Self.input(messages)) {
            if Task.isCancelled { break }
            text += token
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

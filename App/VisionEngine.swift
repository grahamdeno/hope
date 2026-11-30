import Foundation
import UIKit
import LocalLLMClient
import LocalLLMClientLlama
import HopeCore

/// Looks at one photo with the vision model and describes it, then unloads at once.
/// The caller unloads the chat and image models first, so only one model is ever in memory.
actor VisionEngine {
    static let shared = VisionEngine()

    enum VisionError: LocalizedError {
        case unreadablePhoto
        var errorDescription: String? { "That photo could not be read." }
    }

    func describe(photo: URL, model: URL, projector: URL, instruction: String = VisionPrompt.instruction) async throws -> String {
        guard let image = UIImage(contentsOfFile: photo.path) else { throw VisionError.unreadablePhoto }
        let parameter = LlamaClient.Parameter(
            context: VisionCatalog.contextTokens,
            temperature: VisionCatalog.temperature,
            topP: 0.9,
            penaltyRepeat: 1.1
        )
        // Local to this call: the model and projector are freed as soon as the description is done.
        let client = try await LocalLLMClient.llama(url: model, mmprojURL: projector, parameter: parameter)
        let input = LLMInput.chat([
            .user(instruction, attachments: [.image(image)]),
        ])
        var text = ""
        for try await token in try await client.textStream(from: input) {
            if Task.isCancelled { break }
            text += token
            if text.count > 4000 { break }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

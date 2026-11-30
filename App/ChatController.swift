import Foundation
import Observation
import SwiftData
import UIKit
import ImageIO
import CoreImage
import UniformTypeIdentifiers
import HopeCore

/// Drives the chat, the setup interview and memory upkeep. Everything stays on the device.
@MainActor
@Observable
final class ChatController {
    private(set) var isGenerating = false
    private(set) var isLoadingModel = false
    private(set) var errorText: String?
    /// The id of the message being written right now.
    private(set) var streamingID: UUID?
    /// The reply as it streams. Only the streaming bubble reads it, so the rest of the chat
    /// does not redraw while she types. The SwiftData message is written once, at the end.
    let live = LiveReply()
    private(set) var isRendering = false
    /// Progress of the Studio picture being made, if any.
    private(set) var studioProgress: Double?
    /// True while the vision model is looking at a photo he attached.
    private(set) var isLooking = false
    /// Writing the hidden description and caption for a photo he asked for.
    private(set) var isPickingPhoto = false
    /// The room he picked in the chat for her photos; nil means "the room his message names, if any".
    var selectedRoomID: UUID?
    /// The last reply failed; ChatView offers Retry.
    private(set) var canRetry = false
    private let vision = VisionEngine.shared
    /// Render progress (0...1) by message id, for the progress ring.
    private(set) var renderProgress: [UUID: Double] = [:]
    private var renderTask: Task<Void, Never>?
    private let images = ImageEngine.shared
    /// What the photo being made is doing right now, for the status row (stage, steps, time left).
    private(set) var renderInfo: RenderInfo?
    /// Bumped for every render, so a render the watchdog gave up on can't clear a newer one's state.
    private var renderGeneration = 0
    private var timedOutRenders: Set<Int> = []
    /// The photo and memory prompts use a short form of the chat when the chat model has just been
    /// (re)loaded: reading the whole 8192-token chat from scratch takes minutes on a phone.
    private var promptCompact = false
    private var pickTimedOut = false
    /// Memory upkeep skipped on a photo turn (so the photo isn't held up); done on the next reply.
    private var owedFacts = false
    private var owedSummary = false

    /// Tokens of chat history used when a photo prompt has to be read from scratch.
    static let compactContext = 2560
    /// Longest wait for her to pick a photo before it's stopped with Retry.
    static let pickTimeout: Double = 180
    /// Longest wait for the photo model to load (the first load of a model can take minutes while the
    /// phone prepares it for the Neural Engine) and for any one step after that.
    static let firstLoadTimeout: Double = 900
    static let loadTimeout: Double = 300
    static let stepTimeout: Double = 180

    struct RenderInfo: Equatable {
        var messageID: UUID
        var firstLoad: Bool
        var startedAt = Date()
        /// When the first step came in, and how far along it was then.
        var stepsStartedAt: Date?
        var firstFraction = 0.0
        var fraction = 0.0
        var lastChange = Date()
        var loading: Bool { fraction <= 0 }
        /// Seconds left, from the pace of the steps so far (nil until a few steps are done).
        var secondsLeft: Double? {
            guard let start = stepsStartedAt, fraction - firstFraction >= 0.08, fraction < 1 else { return nil }
            let pace = Date().timeIntervalSince(start) / (fraction - firstFraction)
            return pace * (1 - fraction)
        }
    }

    var isBusy: Bool { isGenerating || isRendering }

    private var generationTask: Task<Void, Never>?
    private var upkeepTask: Task<Void, Never>?
    /// Whether her last chat prompt had the photo rules, so the memory and photo prompts built after
    /// it start with exactly the same text and the engine reuses what it already read.
    private var photosInPrompt = false
    private let engine = LLMEngine.shared
    private let userName = "Graham"

    // MARK: Loading

    func ensureLoaded(modelStore: ModelStore, settings: AppSettings) async -> Int? {
        guard let url = modelStore.modelURL, let installed = modelStore.installed else {
            errorText = "The model is not installed."
            return nil
        }
        isLoadingModel = true
        defer { isLoadingModel = false }
        // The image model and the chat model are never in memory together.
        await images.unload()
        do {
            let tokens = try await engine.prepare(modelURL: url, sizeBytes: installed.sizeBytes, temperature: Float(settings.temperature))
            UserDefaults.standard.set(tokens, forKey: "loadedContextTokens")
            errorText = nil
            return tokens
        } catch {
            errorText = "Could not load the model: \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: Chat

    func send(_ text: String, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !isBusy else { return }
        context.insert(ChatMessage(role: .user, text: clean))
        try? context.save()
        reply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: true)
    }

    func stop() {
        generationTask?.cancel()
        renderTask?.cancel()
    }

    /// Writes a new version of her last reply.
    func regenerate(context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard !isBusy else { return }
        while let last = Self.chatMessages(in: context).last, last.role == .assistant {
            removeImageFile(last)
            context.delete(last)
            try? context.save()
        }
        reply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: false)
    }

    func edit(_ message: ChatMessage, to text: String, context: ModelContext) {
        message.text = text
        try? context.save()
    }

    /// A deleted message, held for a few seconds so Undo can put it back exactly where it was.
    struct DeletedMessage {
        let id: UUID
        let roleRaw: String
        let text: String
        let createdAt: Date
        let imageFileName: String?
        let imageSeed: Int?
        let imageScene: String?
        let imageNote: String?
        let imageRequest: String?
        let attachmentFileName: String?
        let attachmentDescription: String?
        let attachmentNote: String?
        /// The picture files' bytes, kept in memory only until the Undo window closes.
        let imageData: Data?
        let attachmentData: Data?
    }

    /// The message Undo would restore; cleared after about five seconds.
    private(set) var undoable: DeletedMessage?
    private var undoTask: Task<Void, Never>?

    func delete(_ message: ChatMessage, context: ModelContext) {
        let snapshot = DeletedMessage(
            id: message.id, roleRaw: message.roleRaw, text: message.text, createdAt: message.createdAt,
            imageFileName: message.imageFileName, imageSeed: message.imageSeed, imageScene: message.imageScene,
            imageNote: message.imageNote, imageRequest: message.imageRequest,
            attachmentFileName: message.attachmentFileName, attachmentDescription: message.attachmentDescription,
            attachmentNote: message.attachmentNote,
            imageData: Self.imageURL(message).flatMap { try? Data(contentsOf: $0) },
            attachmentData: Self.attachmentURL(message).flatMap { try? Data(contentsOf: $0) }
        )
        removeImageFile(message)
        context.delete(message)
        try? context.save()
        undoable = snapshot
        undoTask?.cancel()
        undoTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.undoable = nil
        }
    }

    /// Puts the last deleted message back: same id, same time (so the same place), same picture.
    func undoDelete(context: ModelContext) {
        guard let d = undoable else { return }
        undoable = nil
        undoTask?.cancel()
        let message = ChatMessage(role: ChatRole(rawValue: d.roleRaw) ?? .user, text: d.text, createdAt: d.createdAt)
        message.id = d.id
        message.imageSeed = d.imageSeed
        message.imageScene = d.imageScene
        message.imageNote = d.imageNote
        message.imageRequest = d.imageRequest
        message.attachmentDescription = d.attachmentDescription
        message.attachmentNote = d.attachmentNote
        func restore(_ name: String?, _ data: Data?) -> String? {
            guard let name, let data else { return nil }
            let url = Storage.imagesDirectory.appending(path: name)
            guard (try? data.write(to: url, options: [.atomic, .completeFileProtection])) != nil else { return nil }
            Storage.protect(url)
            return name
        }
        message.imageFileName = restore(d.imageFileName, d.imageData)
        message.attachmentFileName = restore(d.attachmentFileName, d.attachmentData)
        context.insert(message)
        try? context.save()
    }

    /// Regenerate any of her messages: a photo is drawn again with a new look; her latest reply is
    /// written again as before; an earlier reply is rewritten in place from the conversation up to it.
    func regenerate(_ message: ChatMessage, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard !isBusy, message.role == .assistant else { return }
        if message.imageScene != nil {
            newLook(message, context: context, modelStore: modelStore)
            return
        }
        let history = Self.chatMessages(in: context)
        guard let index = history.firstIndex(where: { $0.id == message.id }) else { return }
        if history[index...].allSatisfy({ $0.role == .assistant }) {
            regenerate(context: context, modelStore: modelStore, settings: settings)
            return
        }
        isGenerating = true
        errorText = nil
        generationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.streamingID = nil
                self.isGenerating = false
                self.generationTask = nil
            }
            await self.upkeepTask?.value
            guard let tokens = await self.ensureLoaded(modelStore: modelStore, settings: settings) else { return }
            let relationship = Relationship.current(in: context)
            let turns = Self.promptTurns(Array(history[..<index]))
            let prompt = PromptBuilder(userName: self.userName, contextTokens: tokens)
                .build(profile: relationship.profile, facts: Self.facts(in: context).map(\.text), summary: relationship.summary, turns: turns)
            let live = self.live
            live.text = ""
            self.streamingID = message.id
            let batcher = TokenBatcher()
            do {
                try await self.engine.stream(prompt) { token in
                    if let chunk = await batcher.add(token) {
                        await MainActor.run { live.text += chunk }
                    }
                }
                live.text += await batcher.flush()
                let text = ImagePrompt.extractMarker(live.text).text
                if !text.isEmpty, !Task.isCancelled {
                    message.text = text
                    try? context.save()
                }
            } catch {
                self.errorText = "She couldn't answer: \(error.localizedDescription)"
            }
        }
    }

    /// After a failed reply: sends his last message again as-is (no retyping). A photo she couldn't
    /// look at is looked at again first.
    func retry(context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard !isBusy, let last = Self.chatMessages(in: context).last, last.role == .user else { return }
        canRetry = false
        errorText = nil
        if last.attachmentFileName != nil, last.attachmentDescription == nil, let urls = modelStore.visionURLs {
            lookThenReply(last, urls: urls, context: context, modelStore: modelStore, settings: settings)
        } else {
            reply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: true)
        }
    }

    private func reply(context: ModelContext, modelStore: ModelStore, settings: AppSettings, countsAsTurn: Bool) {
        isGenerating = true
        canRetry = false
        errorText = nil
        generationTask = Task { [weak self] in
            await self?.writeReply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: countsAsTurn)
        }
    }

    /// Her reply to everything so far. Runs inside `generationTask`.
    private func writeReply(context: ModelContext, modelStore: ModelStore, settings: AppSettings, countsAsTurn: Bool) async {
        await self.upkeepTask?.value
        guard let tokens = await self.ensureLoaded(modelStore: modelStore, settings: settings) else {
            self.canRetry = true
            self.isGenerating = false
            self.generationTask = nil
            return
        }
        let relationship = Relationship.current(in: context)
        let facts = Self.facts(in: context).map(\.text)
        let history = Self.chatMessages(in: context)
        let turns = Self.promptTurns(history)
        let photos = modelStore.imageState == .ready
        self.photosInPrompt = photos
        // He asked for a photo in plain text: nudge her reply to include one, and make sure one is sent.
        let lastFromHim = history.last { $0.role == .user }
        let wantsPhoto = photos && history.last?.role == .user
            && lastFromHim?.attachmentFileName == nil
            && PhotoIntent.isRequest(lastFromHim?.text ?? "")
        // "closer" / "zoom out" right after one of her photos: the same photo again, tighter or wider.
        if photos, history.last?.role == .user, lastFromHim?.attachmentFileName == nil,
           let text = lastFromHim?.text, ImagePrompt.isZoomFollowUp(text),
           let lastPhoto = history.last(where: { $0.role == .assistant && $0.imageScene != nil }),
           let scene = lastPhoto.imageScene {
            if countsAsTurn { relationship.completedTurns += 1 }
            try? context.save()
            self.isGenerating = false
            self.generationTask = nil
            let request = [lastPhoto.imageRequest, text].compactMap { $0 }.joined(separator: ". ")
            let message = ChatMessage(role: .assistant, text: "")
            message.imageScene = scene
            message.imageRequest = request
            message.imageRoomID = lastPhoto.imageRoomID
            context.insert(message)
            try? context.save()
            self.render(message, seed: lastPhoto.imageSeed.map { UInt32(truncatingIfNeeded: $0) }, context: context, modelStore: modelStore)
            return
        }
        if wantsPhoto {
            // Decided in code, not left to the free chat: a constrained prompt writes the hidden image
            // prompt, then a short caption, and the photo is always sent.
            await self.photoReply(request: lastFromHim?.text, context: context, modelStore: modelStore,
                                  tokens: tokens, countsAsTurn: countsAsTurn)
            return
        }
        self.promptCompact = false
        let prompt = PromptBuilder(userName: self.userName, contextTokens: tokens, photosEnabled: photos)
            .build(profile: relationship.profile, facts: facts, summary: relationship.summary, turns: turns)

        let answer = ChatMessage(role: .assistant, text: "")
        context.insert(answer)
        self.live.text = ""
        self.streamingID = answer.id
        let batcher = TokenBatcher()
        let live = self.live
        var failed = false
        do {
            try await self.engine.stream(prompt) { token in
                if let chunk = await batcher.add(token) {
                    await MainActor.run { live.text += chunk }
                }
            }
        } catch {
            failed = true
            self.errorText = "She couldn't answer: \(error.localizedDescription)"
        }
        live.text += await batcher.flush()
        let (text, photo) = ImagePrompt.extractMarker(live.text)
        answer.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if failed || answer.text.isEmpty { context.delete(answer) }
        if failed {
            // His message stays where it is; Retry sends it again as-is.
            self.canRetry = true
            try? context.save()
            self.streamingID = nil
            self.isGenerating = false
            self.generationTask = nil
            return
        }
        if countsAsTurn { relationship.completedTurns += 1 }
        try? context.save()
        self.streamingID = nil
        var scene = photos ? photo : nil
        var convertedCaption: String?
        if scene == nil, photos, PhotoIntent.describesPhoto(answer.text), !Task.isCancelled {
            // She described a photo in words without the photo line: make it a real photo, and never
            // show the description itself.
            let request = basePrompt(context: context, tokens: tokens, instruction: ImagePrompt.sceneFromReplyInstruction(answer.text))
            if let written = try? await self.engine.complete(request, maxTokens: 160) {
                let parsed = ImagePrompt.parsePhotoReply(written)
                if !parsed.scene.isEmpty {
                    scene = parsed.scene
                    convertedCaption = parsed.caption
                    context.delete(answer)
                    try? context.save()
                }
            }
        }
        // The chat shows only the photo and a short caption she writes for it; the description stays hidden.
        var caption = convertedCaption
        if let scene, caption == nil, !Task.isCancelled {
            caption = await self.writeCaption(scene: scene, context: context, tokens: tokens)
        }
        self.isGenerating = false
        self.generationTask = nil
        // Memory upkeep is queued first; the render waits for it, so the chat model is never unloaded
        // in the middle of it and two models are never in memory together.
        self.scheduleUpkeep(context: context, tokens: tokens, deferred: scene != nil)
        if let scene, !Task.isCancelled {
            // His own words (framing, outfit, setting) go to the image prompt along with her description.
            let request = (history.last?.role == .user && lastFromHim?.attachmentFileName == nil) ? lastFromHim?.text : nil
            self.sendPhoto(scene: scene, caption: caption, request: request, context: context, modelStore: modelStore)
        }
    }

    /// He asked for a photo: the hidden image prompt from a dedicated prompt (not the free chat),
    /// then her caption, then the photo. Nothing but the photo and caption is shown.
    private func photoReply(request: String?, context: ModelContext, modelStore: ModelStore, tokens: Int, countsAsTurn: Bool) async {
        isPickingPhoto = true
        let watchdog = startPickWatchdog()
        defer {
            watchdog.cancel()
            isPickingPhoto = false
            isGenerating = false
            generationTask = nil
        }
        // One call writes both the hidden description and her caption. When the chat model is warm it
        // sits on top of the same prompt as the chat, so only the new instruction is read; right after
        // a load it uses a short form of the chat instead of reading all of it from scratch.
        promptCompact = !(await engine.isWarm)
        let prompt = basePrompt(context: context, tokens: tokens, instruction: ImagePrompt.requestInstruction)
        let written: String
        do {
            written = try await engine.complete(prompt, maxTokens: 160)
        } catch {
            if pickTimedOut {
                errorText = "She took too long to pick a photo. Tap Retry."
            } else if Task.isCancelled {
                return
            } else {
                errorText = "She couldn't pick a photo: \(error.localizedDescription)"
            }
            canRetry = true
            return
        }
        let parsed = ImagePrompt.parsePhotoReply(written)
        let scene = parsed.scene
        guard !scene.isEmpty, !Task.isCancelled else {
            if pickTimedOut {
                errorText = "She took too long to pick a photo. Tap Retry."
                canRetry = true
            } else if !Task.isCancelled {
                errorText = "She couldn't pick a photo. Tap Retry."
                canRetry = true
            }
            return
        }
        var caption = parsed.caption
        if caption == nil { caption = await writeCaption(scene: scene, context: context, tokens: tokens) }
        if pickTimedOut { caption = nil }
        guard !Task.isCancelled || pickTimedOut else { return }
        let relationship = Relationship.current(in: context)
        if countsAsTurn { relationship.completedTurns += 1 }
        try? context.save()
        // Free the generation flags before rendering starts.
        isGenerating = false
        generationTask = nil
        // Memory upkeep waits for the next reply, so the photo isn't held up by it.
        scheduleUpkeep(context: context, tokens: tokens, deferred: true)
        sendPhoto(scene: scene, caption: caption, request: request, context: context, modelStore: modelStore)
    }

    /// The model's photo description, without any marker, quotes or label.
    static func cleanScene(_ written: String) -> String {
        let (text, photo) = ImagePrompt.extractMarker(written)
        let raw = photo ?? text
        return raw.split(separator: "\n").first.map(String.init)?
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”*")) ?? ""
    }

    /// The prompt turns for the chat model. His photos come in as hidden context with his message.
    static func promptTurns(_ messages: [ChatMessage]) -> [PromptMessage] {
        messages.compactMap { message in
            let content: String
            if message.role == .user {
                content = VisionPrompt.turnText(message: message.text, photoDescription: message.attachmentDescription)
            } else if let scene = message.imageScene {
                // Her photo, remembered in the same hidden form she uses to send one.
                content = [message.text, "[photo: \(scene)]"].filter { !$0.isEmpty }.joined(separator: "\n")
            } else {
                content = message.text
            }
            return content.isEmpty ? nil : PromptMessage(role: message.role, content: content)
        }
    }

    // MARK: His photos

    /// Graham sends a photo (with or without text). The chat model leaves memory, the vision model
    /// describes the photo and leaves memory, then the chat model replies with the description as
    /// hidden context. A description that indicates a minor is refused and never passed on.
    func send(_ text: String, photo: Data, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isBusy, let urls = modelStore.visionURLs else { return }
        let fileName: String
        do {
            fileName = try Self.saveAttachment(photo)
        } catch {
            errorText = "Could not keep that photo: \(error.localizedDescription)"
            return
        }
        let message = ChatMessage(role: .user, text: clean)
        message.attachmentFileName = fileName
        context.insert(message)
        try? context.save()
        lookThenReply(message, urls: urls, context: context, modelStore: modelStore, settings: settings)
    }

    /// The vision model looks at his photo, then she replies. Used for a new photo and for Retry.
    private func lookThenReply(_ message: ChatMessage, urls: (model: URL, projector: URL), context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard let fileName = message.attachmentFileName else { return }
        let clean = message.text
        isGenerating = true
        canRetry = false
        isLooking = true
        errorText = nil
        generationTask = Task { [weak self] in
            guard let self else { return }
            await self.upkeepTask?.value
            // Never more than one model in memory.
            await self.engine.unload()
            await self.images.unload()
            let description: String?
            do {
                description = try await self.vision.describe(
                    photo: Storage.imagesDirectory.appending(path: fileName),
                    model: urls.model,
                    projector: urls.projector
                )
            } catch {
                description = nil
                self.errorText = "She couldn't look at the photo: \(error.localizedDescription)"
                self.canRetry = true
            }
            self.isLooking = false
            // She couldn't look: stop here, so Retry looks again instead of replying without it.
            if Task.isCancelled || description == nil {
                self.isGenerating = false
                self.generationTask = nil
                return
            }
            if let description {
                switch VisionPrompt.check(description) {
                case .ok(let seen):
                    message.attachmentDescription = seen
                case .refused:
                    // Hard rule: not passed on, and the photo is not kept.
                    self.removeImageFile(message)
                    message.attachmentFileName = nil
                    message.attachmentNote = "She can't look at that photo."
                }
                try? context.save()
            }
            guard message.attachmentDescription != nil || !clean.isEmpty else {
                self.isGenerating = false
                self.generationTask = nil
                return
            }
            await self.writeReply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: true)
        }
    }

    /// Stores his photo inside the app only: scaled down, re-encoded (which drops location and
    /// other metadata) and written with complete file protection. Never saved to Photos.
    nonisolated static func saveAttachment(_ data: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: VisionCatalog.maxPixelSide,
              ] as CFDictionary),
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.85)
        else { throw VisionEngine.VisionError.unreadablePhoto }
        let name = "his-\(UUID().uuidString).jpg"
        try jpeg.write(to: Storage.imagesDirectory.appending(path: name), options: [.atomic, .completeFileProtection])
        return name
    }

    static func attachmentURL(_ message: ChatMessage) -> URL? {
        message.attachmentFileName.map { Storage.imagesDirectory.appending(path: $0) }
    }

    // MARK: Photos

    /// Graham asks for a photo: she writes what it shows, then it is rendered.
    func requestPhoto(context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard !isBusy, modelStore.imageState == .ready else { return }
        isGenerating = true
        errorText = nil
        generationTask = Task { [weak self] in
            guard let self else { return }
            await self.upkeepTask?.value
            guard let tokens = await self.ensureLoaded(modelStore: modelStore, settings: settings) else {
                self.isGenerating = false
                return
            }
            self.isPickingPhoto = true
            let watchdog = self.startPickWatchdog()
            defer {
                watchdog.cancel()
                self.isPickingPhoto = false
            }
            self.promptCompact = !(await self.engine.isWarm)
            let prompt = self.basePrompt(context: context, tokens: tokens, instruction: ImagePrompt.requestInstruction)
            let parsed = ImagePrompt.parsePhotoReply((try? await self.engine.complete(prompt, maxTokens: 160)) ?? "")
            if self.pickTimedOut || parsed.scene.isEmpty {
                self.errorText = self.pickTimedOut ? "She took too long to pick a photo. Try again." : "She couldn't pick a photo. Try again."
                self.isGenerating = false
                self.generationTask = nil
                return
            }
            let clean = parsed.scene
            var caption = parsed.caption
            if !clean.isEmpty, caption == nil { caption = await self.writeCaption(scene: clean, context: context, tokens: tokens) }
            self.isGenerating = false
            self.generationTask = nil
            guard !clean.isEmpty, !Task.isCancelled else { return }
            self.sendPhoto(scene: clean, caption: caption, context: context, modelStore: modelStore)
        }
    }

    /// A short in-character line to go with a photo, written by the chat model separately from the
    /// hidden image prompt. Nil if it doesn't come out clean (the photo is then shown on its own).
    private func writeCaption(scene: String, context: ModelContext, tokens: Int) async -> String? {
        let prompt = basePrompt(context: context, tokens: tokens, instruction: ImagePrompt.captionInstruction(scene: scene))
        guard let written = try? await engine.complete(prompt, maxTokens: 60) else { return nil }
        return ImagePrompt.cleanCaption(written)
    }

    private func sendPhoto(scene: String, caption: String? = nil, request: String? = nil, context: ModelContext, modelStore: ModelStore) {
        let message = ChatMessage(role: .assistant, text: caption ?? "")
        message.imageScene = scene
        message.imageRequest = request
        // The room he picked, or the one his request names; kept so a re-render uses the same room.
        message.imageRoomID = Self.room(for: request, scene: scene, picked: selectedRoomID, context: context)?.id
        context.insert(message)
        try? context.save()
        render(message, seed: nil, context: context, modelStore: modelStore)
    }

    /// Renders (or re-renders) a photo message. `seed` nil means her saved look. Never silent: if it
    /// can't start, fails, or stalls (watchdog), the photo shows why, with Try again; a model that
    /// fails after a background switch hands over to the one that worked before.
    func render(_ message: ChatMessage, seed: UInt32?, context: ModelContext, modelStore: ModelStore, isFallbackRetry: Bool = false) {
        guard let scene = message.imageScene else { return }
        guard !isBusy else {
            if message.imageFileName == nil { message.imageNote = "She's busy right now. Tap Try again in a moment." }
            try? context.save()
            return
        }
        guard modelStore.imageState == .ready else {
            if message.imageFileName == nil { message.imageNote = "The photo model isn't ready yet (see Settings > Model)." }
            try? context.save()
            return
        }
        isRendering = true
        let id = message.id
        renderGeneration += 1
        let generation = renderGeneration
        let kind = modelStore.imageKind
        let firstLoad = !UserDefaults.standard.bool(forKey: "imageLoaded.\(kind.rawValue)")
        renderProgress[id] = 0
        renderInfo = RenderInfo(messageID: id, firstLoad: firstLoad)
        message.imageNote = nil
        renderTask = Task { [weak self] in
            guard let self else { return }
            // The watchdog: gives up on a model that never starts or a step that never ends.
            let watchdog = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self, self.renderGeneration == generation, let info = self.renderInfo else { return }
                    let waited = Date().timeIntervalSince(info.lastChange)
                    let limit = info.loading ? (info.firstLoad ? Self.firstLoadTimeout : Self.loadTimeout) : Self.stepTimeout
                    if waited > limit {
                        self.timedOutRenders.insert(generation)
                        let reason = info.loading ? "the photo model didn't start in \(Int(limit / 60)) minutes" : "a step took over \(Int(limit / 60)) minutes"
                        self.renderTask?.cancel()
                        self.finishRender(id: id)
                        let switched = modelStore.imageRenderFailed(reason)
                        message.imageNote = switched
                            ? "The photo stalled (\(reason)). Switched back to the photo model that worked; tap Try again."
                            : "The photo stalled (\(reason)). Tap Try again."
                        try? context.save()
                        return
                    }
                }
            }
            defer {
                watchdog.cancel()
                if self.renderGeneration == generation { self.finishRender(id: id) }
            }
            var retryWithFallback = false
            do {
                let (image, useSeed) = try await self.makePicture(
                    scene: scene, request: message.imageRequest, seed: seed, roomID: message.imageRoomID,
                    context: context, modelStore: modelStore
                ) { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.renderGeneration == generation else { return }
                        self.renderProgress[id] = fraction
                        guard var info = self.renderInfo else { return }
                        if info.stepsStartedAt == nil {
                            info.stepsStartedAt = Date()
                            info.firstFraction = fraction
                        }
                        info.fraction = fraction
                        info.lastChange = Date()
                        self.renderInfo = info
                    }
                }
                guard !self.timedOutRenders.contains(generation) else { return }
                guard let data = UIImage(cgImage: image).pngData() else { throw ImageEngine.ImageError.noImage }
                let name = "\(UUID().uuidString).png"
                let url = Storage.imagesDirectory.appending(path: name)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                Storage.protect(url)
                self.removeImageFile(message)
                message.imageFileName = name
                message.imageSeed = Int(useSeed)
                message.imageNote = nil
                UserDefaults.standard.set(true, forKey: "imageLoaded.\(kind.rawValue)")
                modelStore.imageRenderSucceeded()
            } catch PictureError.refused {
                message.imageNote = "She can't send that photo."
            } catch {
                if self.timedOutRenders.contains(generation) {
                    // The watchdog already said why.
                } else if Task.isCancelled {
                    message.imageNote = message.imageFileName == nil ? "Photo stopped. Tap Try again." : nil
                } else if !isFallbackRetry, modelStore.imageRenderFailed(error.localizedDescription) {
                    message.imageNote = "Trying the photo model that worked before…"
                    retryWithFallback = true
                } else {
                    message.imageNote = "The photo didn't come out: \(error.localizedDescription) Tap Try again."
                }
            }
            try? context.save()
            if retryWithFallback {
                // Runs after this render has cleared its busy state.
                Task { @MainActor [weak self] in
                    self?.render(message, seed: seed, context: context, modelStore: modelStore, isFallbackRetry: true)
                }
            }
        }
    }

    /// Try again on a photo that didn't come out, with the same look.
    func retryPhoto(_ message: ChatMessage, context: ModelContext, modelStore: ModelStore) {
        render(message, seed: message.imageSeed.map { UInt32(truncatingIfNeeded: $0) }, context: context, modelStore: modelStore)
    }

    private func finishRender(id: UUID) {
        renderProgress[id] = nil
        renderInfo = nil
        isRendering = false
        renderTask = nil
    }

    /// His own extra body-part words for detail shots (Settings > Model > Photo prompts).
    static var extraDetailWords: [String] {
        (UserDefaults.standard.string(forKey: "detailWords") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Stops the running generation if picking a photo takes longer than `pickTimeout`.
    private func startPickWatchdog() -> Task<Void, Never> {
        pickTimedOut = false
        return Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.pickTimeout))
            guard !Task.isCancelled, let self else { return }
            self.pickTimedOut = true
            self.generationTask?.cancel()
        }
    }

    enum PictureError: LocalizedError {
        case refused
        var errorDescription: String? { "She can't make that picture. Everyone in it has to be an adult." }
    }

    /// One picture of her: framing from the request, the matching look reference (if any), her saved
    /// seed unless `seed` is given, and the adult-only prompt rules. The chat model leaves memory first.
    /// Used by her chat photos and by the Studio.
    func makePicture(scene: String, request: String?, seed: UInt32?, roomID: UUID? = nil, context: ModelContext, modelStore: ModelStore,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> (CGImage, UInt32) {
        let relationship = Relationship.current(in: context)
        let extraParts = Self.extraDetailWords
        let shot = ImagePrompt.framing(request: request, scene: scene, extraParts: extraParts)
        let useSeed: UInt32
        if let seed {
            useSeed = seed
        } else if let saved = relationship.lookSeed {
            useSeed = UInt32(truncatingIfNeeded: saved)
        } else {
            useSeed = UInt32.random(in: 1...UInt32.max)
            relationship.lookSeed = Int(useSeed)
        }
        // The reference whose framing matches this photo; none fits means text-to-image with her seed.
        let side = modelStore.imageSpec.imageSize
        // A room wins over her look photo: its photo is the starting image, kept mostly as it is, and
        // she is added into it. Without a room photo (or a model that can start from one) the room's
        // name still sets the scene.
        let room = roomID.flatMap { Self.room(id: $0, context: context) }
            ?? Self.room(for: request, scene: scene, picked: nil, context: context)
        var reference: CGImage?
        var strength = LookReference.strength(closeness: relationship.lookCloseness)
        var setScene = scene
        if let room {
            setScene = Rooms.setting(room.name) + ", " + scene
            if modelStore.canUseReference, let index = Rooms.photoIndex(count: room.photos.count, seed: useSeed) {
                reference = Self.roomStartImage(room.photos[index], side: side)
                strength = Rooms.defaultStrength
            }
        }
        // Her look photos are not used as the starting image any more: image-to-image keeps the
        // reference's composition, so a face photo made every picture a headshot whatever he asked
        // for. Her look reaches the photo as words (the look tags read from her photos) instead.
        guard case .ok(let prompt, let negative) = ImagePrompt.build(
            appearance: relationship.profile.appearance,
            scene: setScene,
            request: request,
            hasReference: reference != nil,
            illustrated: modelStore.imageSpec.illustrated,
            extraParts: extraParts
        ) else { throw PictureError.refused }
        let spec = modelStore.imageSpec
        PhotoDebugLog.add(PhotoDebugEntry(
            model: spec.displayName, framing: shot.label, request: request ?? "", prompt: prompt, negative: negative,
            start: reference == nil ? "text to image" : "room photo, strength \(String(format: "%.2f", strength))",
            steps: spec.stepCount, size: spec.imageSize
        ))
        // Memory upkeep finishes first, then the chat model leaves memory before the image model loads.
        await upkeepTask?.value
        await engine.unload()
        let image = try await images.render(
            spec: modelStore.imageSpec, folder: modelStore.imageFolder, prompt: prompt, negative: negative, seed: useSeed,
            reference: reference, strength: strength, progress: progress
        )
        return (image, useSeed)
    }

    /// Studio: renders a picture with the chat's busy state, so chat and Studio never run models at once.
    func studioPicture(scene: String, request: String?, seed: UInt32?, roomID: UUID? = nil, context: ModelContext, modelStore: ModelStore) async throws -> (CGImage, UInt32) {
        guard !isBusy else { throw StudioBusy() }
        isRendering = true
        studioProgress = 0
        defer {
            isRendering = false
            studioProgress = nil
        }
        return try await makePicture(scene: scene, request: request, seed: seed, roomID: roomID, context: context, modelStore: modelStore) { fraction in
            Task { @MainActor [weak self] in
                if self?.studioProgress != nil { self?.studioProgress = fraction }
            }
        }
    }

    /// Studio: a short piece of text from her (a caption, a script), with her persona as the system prompt.
    func studioText(instruction: String, maxTokens: Int, context: ModelContext, modelStore: ModelStore, settings: AppSettings) async throws -> String {
        guard !isBusy else { throw StudioBusy() }
        isGenerating = true
        defer { isGenerating = false }
        guard let tokens = await ensureLoaded(modelStore: modelStore, settings: settings) else { throw StudioBusy(message: errorText ?? "She couldn't wake up.") }
        let prompt = basePrompt(context: context, tokens: tokens, instruction: instruction)
        return try await engine.complete(prompt, maxTokens: maxTokens)
    }

    struct StudioBusy: LocalizedError {
        var message = "She's busy in the chat. Try again in a moment."
        var errorDescription: String? { message }
    }

    /// Saves this photo's seed as her look for every photo after it.
    func keepLook(_ message: ChatMessage, context: ModelContext) {
        guard let seed = message.imageSeed else { return }
        Relationship.current(in: context).lookSeed = seed
        try? context.save()
    }

    func newLook(_ message: ChatMessage, context: ModelContext, modelStore: ModelStore) {
        render(message, seed: UInt32.random(in: 1...UInt32.max), context: context, modelStore: modelStore)
    }

    // MARK: Her look from a photo

    static func lookRefURL(_ ref: LookRef) -> URL {
        Storage.imagesDirectory.appending(path: ref.fileName)
    }

    /// The 512 x 512 start image for one reference. A close-up is cropped to a square around the
    /// upper middle (where a face usually is); waist-up and full-body photos are fitted whole onto a
    /// blurred copy of themselves, so her body isn't cropped away.
    static func startImage(for ref: LookRef, framing: ImagePrompt.Framing, side pixels: Int = LookReference.side) -> CGImage? {
        guard let image = UIImage(contentsOfFile: lookRefURL(ref).path)?.cgImage else { return nil }
        let side = CGFloat(pixels)
        let size = CGSize(width: side, height: side)
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let fill = max(side / w, side / h)
        let fillRect = CGRect(x: (side - w * fill) / 2, y: framing == .closeUp ? min(0, (side - h * fill) / 3) : (side - h * fill) / 2,
                              width: w * fill, height: h * fill)
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let ui = UIImage(cgImage: image)
            if framing == .closeUp {
                ui.draw(in: fillRect)
                return
            }
            if let blurred = blurred(image) {
                UIImage(cgImage: blurred).draw(in: fillRect)
            } else {
                UIColor(white: 0.5, alpha: 1).setFill()
                UIRectFill(CGRect(origin: .zero, size: size))
            }
            let fit = min(side / w, side / h)
            ui.draw(in: CGRect(x: (side - w * fit) / 2, y: (side - h * fit) / 2, width: w * fit, height: h * fit))
        }
        return rendered.cgImage
    }

    private static func blurred(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(24.0, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return CIContext().createCGImage(output, from: input.extent)
    }

    /// Adds one reference photo, inside the app only: scaled to at most 1024 px, re-encoded (dropping
    /// location and other metadata), complete file protection. Never saved to Photos. Returns its file name.
    @discardableResult
    func addLookReference(_ data: Data, framing: ImagePrompt.Framing? = nil, context: ModelContext) throws -> String {
        let relationship = Relationship.current(in: context)
        guard relationship.lookRefs.count < LookReference.maxReferences else { throw LookError.full }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1024,
              ] as CFDictionary),
              let normalized = VisionImage.normalize(scaled, maxSide: 1024),
              let jpeg = UIImage(cgImage: normalized).jpegData(compressionQuality: 0.92)
        else { throw VisionEngine.VisionError.unreadablePhoto }
        let name = "her-look-\(UUID().uuidString).jpg"
        let url = Storage.imagesDirectory.appending(path: name)
        try jpeg.write(to: url, options: [.atomic, .completeFileProtection])
        Storage.protect(url)
        relationship.lookRefs.append(LookRef(fileName: name, framing: framing))
        relationship.lookReferenceOffered = true
        try? context.save()
        return name
    }

    enum LookError: LocalizedError {
        case full
        var errorDescription: String? { "She already has \(LookReference.maxReferences) photos for her look. Remove one first." }
    }

    func removeLookReference(_ fileName: String, context: ModelContext) {
        let relationship = Relationship.current(in: context)
        try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: fileName))
        relationship.lookRefs.removeAll { $0.fileName == fileName }
        try? context.save()
    }

    /// A hand tag always wins over the vision model's.
    func tagLookReference(_ fileName: String, framing: ImagePrompt.Framing?, context: ModelContext) {
        let relationship = Relationship.current(in: context)
        var refs = relationship.lookRefs
        guard let i = refs.firstIndex(where: { $0.fileName == fileName }) else { return }
        refs[i].framing = framing
        refs[i].taggedByVision = false
        relationship.lookRefs = refs
        try? context.save()
    }

    enum LookResult: Equatable {
        /// `look` is nil when the appearance wasn't (re)written.
        case done(look: String?, tagged: Int)
        /// One or more photos indicated a minor and were removed.
        case refused(removed: Int)
        case failed(String)
    }

    /// With the vision model on the phone, in one model load: tags each untagged photo by framing
    /// (never overriding a hand tag), then writes her look from all the photos together (he can edit it).
    /// The adult-only check applies to every answer: a photo that indicates a minor is deleted, and if
    /// the combined answer indicates one, every reference is deleted and nothing is written.
    func analyzeLook(context: ModelContext, modelStore: ModelStore, writeAppearance: Bool = true) async -> LookResult {
        let relationship = Relationship.current(in: context)
        let refs = relationship.lookRefs
        guard !refs.isEmpty else { return .failed("No photos for her look yet.") }
        guard let urls = modelStore.visionURLs else { return .failed("The vision model is not on this phone.") }
        guard !isBusy else { return .failed("She's busy. Try again in a moment.") }
        isGenerating = true
        isLooking = true
        defer {
            isLooking = false
            isGenerating = false
        }
        // Never more than one model in memory, and never unloaded under memory upkeep.
        await upkeepTask?.value
        await engine.unload()
        await images.unload()

        let toTag = refs.filter { $0.framing == nil }
        var jobs = toTag.map { VisionEngine.Job(photos: [Self.lookRefURL($0)], instruction: VisionPrompt.framingInstruction) }
        if writeAppearance {
            jobs.append(VisionEngine.Job(photos: refs.map(Self.lookRefURL), instruction: VisionPrompt.combinedAppearanceInstruction(count: refs.count)))
        }
        let answers: [Result<String, Error>]
        do {
            answers = try await vision.run(jobs, model: urls.model, projector: urls.projector)
        } catch {
            return .failed("She couldn't look at the photos: \(error.localizedDescription)")
        }

        var removed: [String] = []
        var tags: [String: ImagePrompt.Framing] = [:]
        var firstError: String?
        for (ref, answer) in zip(toTag, answers) {
            switch answer {
            case .success(let text):
                if case .refused = VisionPrompt.check(text) { removed.append(ref.fileName); continue }
                if let framing = VisionPrompt.framingTag(text) { tags[ref.fileName] = framing }
            case .failure(let error):
                firstError = firstError ?? error.localizedDescription
            }
        }
        var look: String?
        if writeAppearance, let combined = answers.last, answers.count == jobs.count {
            switch combined {
            case .success(let text):
                switch VisionPrompt.check(text) {
                case .ok(let written): look = written
                case .refused: removed = refs.map(\.fileName)
                }
            case .failure(let error):
                firstError = firstError ?? error.localizedDescription
            }
        }
        if !removed.isEmpty {
            for name in removed { removeLookReference(name, context: context) }
            return .refused(removed: removed.count)
        }
        var updated = relationship.lookRefs
        for i in updated.indices {
            if let tag = tags[updated[i].fileName], updated[i].framing == nil {
                updated[i].framing = tag
                updated[i].taggedByVision = true
            }
        }
        relationship.lookRefs = updated
        if let look {
            var profile = relationship.profile
            profile.appearance = look
            relationship.profile = profile
        }
        try? context.save()
        if look == nil && tags.isEmpty, let firstError {
            return .failed("She couldn't look at the photos: \(firstError)")
        }
        return .done(look: look, tagged: tags.count)
    }

    static func imageURL(_ message: ChatMessage) -> URL? {
        message.imageFileName.map { Storage.imagesDirectory.appending(path: $0) }
    }

    private func removeImageFile(_ message: ChatMessage) {
        if let url = Self.imageURL(message) { try? FileManager.default.removeItem(at: url) }
        if let url = Self.attachmentURL(message) { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Memory upkeep

    /// `deferred`: a photo is about to be made; what's due is remembered and done after the next reply.
    private func scheduleUpkeep(context: ModelContext, tokens: Int, deferred: Bool = false) {
        let relationship = Relationship.current(in: context)
        let turns = relationship.completedTurns
        var doFacts = MemoryRules.shouldExtractFacts(completedTurns: turns)
        var doSummary = MemoryRules.shouldSummarize(completedTurns: turns) && relationship.summaryUpdatedAtTurn != turns
        if deferred {
            owedFacts = owedFacts || doFacts
            owedSummary = owedSummary || doSummary
            return
        }
        doFacts = doFacts || owedFacts
        doSummary = doSummary || owedSummary
        owedFacts = false
        owedSummary = false
        guard doFacts || doSummary else { return }
        upkeepTask = Task { [weak self] in
            guard let self else { return }
            if doFacts { await self.updateFacts(context: context, tokens: tokens) }
            if doSummary { await self.updateSummary(context: context, tokens: tokens) }
            self.upkeepTask = nil
        }
    }

    /// Her chat prompt exactly as she last read it (same rules, same turns, same cut), plus one
    /// instruction at the end. The engine keeps what it already read and only reads the instruction,
    /// instead of re-reading thousands of tokens for each caption, photo, fact and summary call.
    private func basePrompt(context: ModelContext, tokens: Int, instruction: String) -> [PromptMessage] {
        let relationship = Relationship.current(in: context)
        let turns = Self.promptTurns(Self.chatMessages(in: context))
        let used = promptCompact ? min(tokens, Self.compactContext) : tokens
        var prompt = PromptBuilder(userName: userName, contextTokens: used, photosEnabled: photosInPrompt)
            .build(profile: relationship.profile, facts: Self.facts(in: context).map(\.text), summary: relationship.summary, turns: turns)
        prompt.append(PromptMessage(role: .user, content: "[Memory note, not part of the conversation] " + instruction))
        return prompt
    }

    private func updateFacts(context: ModelContext, tokens: Int) async {
        let known = Self.facts(in: context).map(\.text)
        let prompt = basePrompt(context: context, tokens: tokens, instruction: MemoryRules.factsInstruction(known: known, userName: userName))
        guard let reply = try? await engine.complete(prompt) else { return }
        for fact in MemoryRules.parseFacts(reply, known: known) {
            context.insert(RememberedFact(text: fact))
        }
        try? context.save()
    }

    private func updateSummary(context: ModelContext, tokens: Int) async {
        let relationship = Relationship.current(in: context)
        let prompt = basePrompt(context: context, tokens: tokens, instruction: MemoryRules.summaryInstruction(previous: relationship.summary, userName: userName))
        guard let reply = try? await engine.complete(prompt), !reply.isEmpty else { return }
        relationship.summary = reply
        relationship.summaryUpdatedAt = Date()
        relationship.summaryUpdatedAtTurn = relationship.completedTurns
        try? context.save()
    }

    // MARK: Setup interview

    func startSetupIfNeeded(context: ModelContext) {
        let relationship = Relationship.current(in: context)
        guard !relationship.setupComplete else { return }
        if Self.setupMessages(in: context).isEmpty, let step = SetupInterview.nextStep(after: 0) {
            context.insert(ChatMessage(role: .assistant, text: step.question, isSetup: true))
            try? context.save()
        }
    }

    func answerSetup(_ text: String, context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let relationship = Relationship.current(in: context)
        guard let step = SetupInterview.nextStep(after: relationship.setupAnswered) else { return }
        context.insert(ChatMessage(role: .user, text: clean, isSetup: true, createdAt: Date()))
        var profile = relationship.profile
        profile[step.field] = clean
        relationship.profile = profile
        relationship.setupAnswered += 1
        if let next = SetupInterview.nextStep(after: relationship.setupAnswered) {
            context.insert(ChatMessage(role: .assistant, text: next.question, isSetup: true, createdAt: Date().addingTimeInterval(0.01)))
        } else {
            context.insert(ChatMessage(role: .assistant, text: SetupInterview.closing, isSetup: true, createdAt: Date().addingTimeInterval(0.01)))
            relationship.setupComplete = true
        }
        try? context.save()
    }

    // MARK: Clearing

    func clearEverything(context: ModelContext) {
        stop()
        try? FileManager.default.removeItem(at: Storage.imagesDirectory)
        try? context.delete(model: ChatMessage.self)
        try? context.delete(model: RememberedFact.self)
        try? context.delete(model: CaptionedPhoto.self)
        try? context.delete(model: Comic.self)
        try? context.delete(model: Room.self)
        UserDefaults.standard.set(false, forKey: "roomsSeeded")
        selectedRoomID = nil
        let relationship = Relationship.current(in: context)
        relationship.summary = ""
        relationship.lookRefs = []
        relationship.summaryUpdatedAt = nil
        relationship.summaryUpdatedAtTurn = 0
        relationship.completedTurns = 0
        try? context.save()
    }

    // MARK: Queries

    static func chatMessages(in context: ModelContext) -> [ChatMessage] {
        let descriptor = FetchDescriptor<ChatMessage>(
            predicate: #Predicate { $0.isSetup == false },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    static func setupMessages(in context: ModelContext) -> [ChatMessage] {
        let descriptor = FetchDescriptor<ChatMessage>(
            predicate: #Predicate { $0.isSetup == true },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    static func facts(in context: ModelContext) -> [RememberedFact] {
        (try? context.fetch(FetchDescriptor<RememberedFact>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }
}

/// The streaming reply's text, observed only by the bubble that shows it.
@MainActor
@Observable
final class LiveReply {
    var text = ""
}

/// Collects tokens off the main thread and hands them over in batches (see StreamThrottle).
actor TokenBatcher {
    private var throttle = StreamThrottle()
    private let start = ContinuousClock.now

    func add(_ token: String) -> String? {
        let elapsed = ContinuousClock.now - start
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return throttle.add(token, at: seconds)
    }

    func flush() -> String { throttle.flush() }
}

// MARK: Rooms

extension ChatController {
    static func rooms(in context: ModelContext) -> [Room] {
        let descriptor = FetchDescriptor<Room>(sortBy: [SortDescriptor(\.order), SortDescriptor(\.createdAt)])
        return (try? context.fetch(descriptor)) ?? []
    }

    static func room(id: UUID, context: ModelContext) -> Room? {
        rooms(in: context).first { $0.id == id }
    }

    /// The picked room, else the one his request (or her description) names.
    static func room(for request: String?, scene: String, picked: UUID?, context: ModelContext) -> Room? {
        let all = rooms(in: context)
        if let picked, let room = all.first(where: { $0.id == picked }) { return room }
        let names = all.map(\.name)
        if let request, let i = Rooms.named(in: request, names: names) { return all[i] }
        if let i = Rooms.named(in: scene, names: names) { return all[i] }
        return nil
    }

    /// Bedroom, Kitchen and Living Room, once, with no photos.
    static func seedRoomsIfNeeded(context: ModelContext) {
        guard !UserDefaults.standard.bool(forKey: "roomsSeeded") else { return }
        if rooms(in: context).isEmpty {
            for (i, name) in Rooms.defaultNames.enumerated() { context.insert(Room(name: name, order: i)) }
            try? context.save()
        }
        UserDefaults.standard.set(true, forKey: "roomsSeeded")
    }

    @discardableResult
    func addRoom(named raw: String, context: ModelContext) -> Room? {
        guard let name = Rooms.cleanName(raw) else { return nil }
        let order = (Self.rooms(in: context).map(\.order).max() ?? -1) + 1
        let room = Room(name: name, order: order)
        context.insert(room)
        try? context.save()
        return room
    }

    func renameRoom(_ room: Room, to raw: String, context: ModelContext) {
        guard let name = Rooms.cleanName(raw) else { return }
        room.name = name
        try? context.save()
    }

    func deleteRoom(_ room: Room, context: ModelContext) {
        for name in room.photos { try? FileManager.default.removeItem(at: Self.roomPhotoURL(name)) }
        if selectedRoomID == room.id { selectedRoomID = nil }
        context.delete(room)
        try? context.save()
    }

    static func roomPhotoURL(_ name: String) -> URL {
        Storage.imagesDirectory.appending(path: name)
    }

    /// Adds a room photo inside the app only: at most 1024 px, re-encoded (no location or other
    /// metadata), complete file protection. Never saved to Photos.
    func addRoomPhoto(_ data: Data, to room: Room, context: ModelContext) throws {
        guard room.photos.count < Rooms.maxPhotos else { throw RoomError.full }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1024,
              ] as CFDictionary),
              let normalized = VisionImage.normalize(scaled, maxSide: 1024),
              let jpeg = UIImage(cgImage: normalized).jpegData(compressionQuality: 0.92)
        else { throw VisionEngine.VisionError.unreadablePhoto }
        let name = "room-\(UUID().uuidString).jpg"
        let url = Self.roomPhotoURL(name)
        try jpeg.write(to: url, options: [.atomic, .completeFileProtection])
        Storage.protect(url)
        room.photos.append(name)
        try? context.save()
    }

    func removeRoomPhoto(_ name: String, from room: Room, context: ModelContext) {
        try? FileManager.default.removeItem(at: Self.roomPhotoURL(name))
        room.photos.removeAll { $0 == name }
        try? context.save()
    }

    enum RoomError: LocalizedError {
        case full
        var errorDescription: String? { "A room can have \(Rooms.maxPhotos) photos. Remove one first." }
    }

    /// With the vision model on the phone: removes room photos that show any person, so no one is ever
    /// carried into a generated picture. Returns how many were removed, or nil if it couldn't check.
    func checkRoomPhotos(_ names: [String], in room: Room, context: ModelContext, modelStore: ModelStore) async -> Int? {
        guard !names.isEmpty, let urls = modelStore.visionURLs, !isBusy else { return nil }
        isGenerating = true
        isLooking = true
        defer {
            isLooking = false
            isGenerating = false
        }
        await upkeepTask?.value
        await engine.unload()
        await images.unload()
        let jobs = names.map { VisionEngine.Job(photos: [Self.roomPhotoURL($0)], instruction: Rooms.peopleInstruction) }
        guard let answers = try? await vision.run(jobs, model: urls.model, projector: urls.projector) else { return nil }
        var removed = 0
        for (name, answer) in zip(names, answers) {
            // Unclear answers are treated as "someone is there": the photo isn't kept.
            let count = (try? answer.get()).flatMap(Rooms.peopleCount) ?? 1
            if count > 0 {
                removeRoomPhoto(name, from: room, context: context)
                removed += 1
            }
        }
        return removed
    }

    /// The starting image from a room photo: filled and center-cropped to the model's square size, so
    /// the room keeps its proportions.
    static func roomStartImage(_ name: String, side pixels: Int) -> CGImage? {
        guard let image = UIImage(contentsOfFile: roomPhotoURL(name).path) else { return nil }
        let side = CGFloat(pixels)
        let w = image.size.width, h = image.size.height
        guard w > 0, h > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let fill = max(side / w, side / h)
        let rect = CGRect(x: (side - w * fill) / 2, y: (side - h * fill) / 2, width: w * fill, height: h * fill)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: rect)
        }.cgImage
    }
}

// MARK: Studio: his own photos

extension ChatController {
    /// One of his photos for the captions library, inside the app only: at most 2048 px, re-encoded
    /// (no location or other metadata), complete file protection. Never saved to Photos.
    nonisolated static func importStudioPhoto(_ data: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2048,
              ] as CFDictionary),
              let normalized = VisionImage.normalize(scaled, maxSide: 2048),
              let jpeg = UIImage(cgImage: normalized).jpegData(compressionQuality: 0.92)
        else { throw VisionEngine.VisionError.unreadablePhoto }
        let name = "studio-import-\(UUID().uuidString).jpg"
        let url = Storage.imagesDirectory.appending(path: name)
        try jpeg.write(to: url, options: [.atomic, .completeFileProtection])
        Storage.protect(url)
        return name
    }

    /// The vision model reads one of his photos (with the adult check), for her caption. Uses the
    /// chat's busy state, and the chat and image models leave memory first.
    func studioSee(_ fileName: String, modelStore: ModelStore) async throws -> String {
        guard let urls = modelStore.visionURLs else {
            throw StudioBusy(message: "Download \"Seeing your photos\" in Settings > Model so she can see it.")
        }
        guard !isBusy else { throw StudioBusy() }
        isGenerating = true
        isLooking = true
        defer {
            isLooking = false
            isGenerating = false
        }
        await upkeepTask?.value
        await engine.unload()
        await images.unload()
        let text = try await vision.describe(photo: Storage.imagesDirectory.appending(path: fileName),
                                             model: urls.model, projector: urls.projector)
        switch VisionPrompt.check(text) {
        case .ok(let seen): return seen
        case .refused: throw PictureError.refused
        }
    }
}

import Foundation
import Observation
import SwiftData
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

    private var generationTask: Task<Void, Never>?
    private var upkeepTask: Task<Void, Never>?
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
        do {
            let tokens = try await engine.prepare(modelURL: url, sizeBytes: installed.sizeBytes, temperature: Float(settings.temperature))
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
        guard !clean.isEmpty, !isGenerating else { return }
        context.insert(ChatMessage(role: .user, text: clean))
        try? context.save()
        reply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: true)
    }

    func stop() {
        generationTask?.cancel()
    }

    /// Writes a new version of her last reply.
    func regenerate(context: ModelContext, modelStore: ModelStore, settings: AppSettings) {
        guard !isGenerating else { return }
        let messages = Self.chatMessages(in: context)
        if let last = messages.last, last.role == .assistant {
            context.delete(last)
            try? context.save()
        }
        reply(context: context, modelStore: modelStore, settings: settings, countsAsTurn: false)
    }

    func edit(_ message: ChatMessage, to text: String, context: ModelContext) {
        message.text = text
        try? context.save()
    }

    func delete(_ message: ChatMessage, context: ModelContext) {
        context.delete(message)
        try? context.save()
    }

    private func reply(context: ModelContext, modelStore: ModelStore, settings: AppSettings, countsAsTurn: Bool) {
        isGenerating = true
        errorText = nil
        generationTask = Task { [weak self] in
            guard let self else { return }
            await self.upkeepTask?.value
            guard let tokens = await self.ensureLoaded(modelStore: modelStore, settings: settings) else {
                self.isGenerating = false
                return
            }
            let relationship = Relationship.current(in: context)
            let facts = Self.facts(in: context).map(\.text)
            let turns = Self.chatMessages(in: context).map { PromptMessage(role: $0.role, content: $0.text) }
            let prompt = PromptBuilder(userName: self.userName, contextTokens: tokens)
                .build(profile: relationship.profile, facts: facts, summary: relationship.summary, turns: turns)

            let answer = ChatMessage(role: .assistant, text: "")
            context.insert(answer)
            self.streamingID = answer.id
            do {
                try await self.engine.stream(prompt) { token in
                    await MainActor.run { answer.text += token }
                }
            } catch {
                self.errorText = "She couldn't answer: \(error.localizedDescription)"
            }
            answer.text = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if answer.text.isEmpty { context.delete(answer) }
            if countsAsTurn { relationship.completedTurns += 1 }
            try? context.save()
            self.streamingID = nil
            self.isGenerating = false
            self.generationTask = nil
            self.scheduleUpkeep(context: context, tokens: tokens)
        }
    }

    // MARK: Memory upkeep

    private func scheduleUpkeep(context: ModelContext, tokens: Int) {
        let relationship = Relationship.current(in: context)
        let turns = relationship.completedTurns
        let doFacts = MemoryRules.shouldExtractFacts(completedTurns: turns)
        let doSummary = MemoryRules.shouldSummarize(completedTurns: turns) && relationship.summaryUpdatedAtTurn != turns
        guard doFacts || doSummary else { return }
        upkeepTask = Task { [weak self] in
            guard let self else { return }
            if doFacts { await self.updateFacts(context: context, tokens: tokens) }
            if doSummary { await self.updateSummary(context: context, tokens: tokens) }
            self.upkeepTask = nil
        }
    }

    private func basePrompt(context: ModelContext, tokens: Int, instruction: String, recent: Int) -> [PromptMessage] {
        let relationship = Relationship.current(in: context)
        let turns = Self.chatMessages(in: context).suffix(recent).map { PromptMessage(role: $0.role, content: $0.text) }
        var prompt = PromptBuilder(userName: userName, contextTokens: tokens, replyReserve: 1024)
            .build(profile: relationship.profile, facts: Self.facts(in: context).map(\.text), summary: relationship.summary, turns: Array(turns))
        prompt.append(PromptMessage(role: .user, content: "[Memory note, not part of the conversation] " + instruction))
        return prompt
    }

    private func updateFacts(context: ModelContext, tokens: Int) async {
        let known = Self.facts(in: context).map(\.text)
        let prompt = basePrompt(context: context, tokens: tokens, instruction: MemoryRules.factsInstruction(known: known, userName: userName), recent: MemoryRules.factsEvery * 2)
        guard let reply = try? await engine.complete(prompt) else { return }
        for fact in MemoryRules.parseFacts(reply, known: known) {
            context.insert(RememberedFact(text: fact))
        }
        try? context.save()
    }

    private func updateSummary(context: ModelContext, tokens: Int) async {
        let relationship = Relationship.current(in: context)
        let prompt = basePrompt(context: context, tokens: tokens, instruction: MemoryRules.summaryInstruction(previous: relationship.summary, userName: userName), recent: MemoryRules.summaryEvery * 2)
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
        try? context.delete(model: ChatMessage.self)
        try? context.delete(model: RememberedFact.self)
        let relationship = Relationship.current(in: context)
        relationship.summary = ""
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

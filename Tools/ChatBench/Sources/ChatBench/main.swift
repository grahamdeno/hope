import Foundation
import LocalLLMClientLlama
import HopeCore

// ChatBench <chat.gguf> <draft.gguf|-> [repeats]
//
// Prints one line per run and a JSON summary. Conversations are neutral placeholders (NAME_A,
// FACT_A); nothing here is a persona or a real prompt.

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: ChatBench <chat.gguf> <draft.gguf|-> [repeats]")
    exit(2)
}
let modelURL = URL(fileURLWithPath: args[1])
let draftURL: URL? = args[2] == "-" ? nil : URL(fileURLWithPath: args[2])
let repeats = args.count > 3 ? Int(args[3]) ?? 3 : 3
func size(_ url: URL) -> Int64 { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0 }

// MARK: Placeholder conversation

let fillers = [
    "NAME_A told me about FACT_A again today and I kept thinking about it on the walk home.",
    "The weather turned cold, so I made tea and sat by the window for a while.",
    "Work ran long. The meeting about the schedule went in circles for an hour.",
    "I found the book you mentioned, FACT_B, at the little shop near the station.",
    "We should plan something for the weekend, maybe the park if it stays dry.",
    "I tried the recipe from last week and it came out better the second time.",
]
func history(turns: Int) -> [PromptMessage] {
    (0..<turns).map { i in
        PromptMessage(role: i % 2 == 0 ? .user : .assistant,
                      content: fillers[i % fillers.count] + " " + fillers[(i * 7 + 3) % fillers.count])
    }
}
let system = PromptMessage(role: .system, content: """
You are NAME_A, chatting by text with NAME_B. Reply in two or three warm, natural sentences. \
Known facts: FACT_A, FACT_B. Placeholder memory lines follow.
""" + String(repeating: "\n- A remembered placeholder detail about FACT_A.", count: 24))
let trimmedSystem = PromptMessage(role: .system, content: """
You are NAME_A, chatting by text with NAME_B. Reply in two or three warm, natural sentences. \
Known facts: FACT_A, FACT_B. Placeholder memory lines follow.
""" + String(repeating: "\n- A remembered placeholder detail about FACT_A.", count: 15)
    + "\nSummary of earlier chat: they talked about FACT_A, the weekend and a recipe.")

/// The pre-build-14 prompt: the whole recent history up to the context.
let longPrompt = [system] + history(turns: 120) + [PromptMessage(role: .user, content: "How was your day? Tell me one thing that made you smile.")]

/// Build 14: a summary plus at most `ContextTrim.turnTokensWithSummary` tokens of turns, and the
/// smaller memory budget.
func trimmed(_ engine: LLMEngine) async throws -> [PromptMessage] {
    var turns = history(turns: 120)
    while try await engine.countTokens(turns) > ContextTrim.turnTokensWithSummary, turns.count > 2 { turns.removeFirst(2) }
    return [trimmedSystem] + turns + [PromptMessage(role: .user, content: "How was your day? Tell me one thing that made you smile.")]
}

// MARK: Runs

struct Row: Codable {
    var config: String
    var promptTokens: Int
    var ttft: Double
    var tokensPerSecond: Double
    var tokens: Int
    var acceptance: Double
    var usedDraft: Bool
}
var rows: [Row] = []

func run(_ name: String, kv: ggml_type, draft: Bool, trim: Bool) async throws {
    ChatRunner.kvType = kv
    let engine = LLMEngine()
    for r in 0..<repeats {
        await engine.unload()
        _ = try await engine.prepare(modelURL: modelURL, sizeBytes: size(modelURL), temperature: 0.8,
                                     draftURL: draft ? draftURL : nil, draftBytes: draftURL.map(size) ?? 0, availableMemory: 0)
        let prompt: [PromptMessage]
        if trim {
            prompt = try await trimmed(engine)
        } else {
            prompt = longPrompt
        }
        _ = try await engine.complete(prompt, maxTokens: 160)
        guard let s = await engine.lastStats else { continue }
        let row = Row(config: name, promptTokens: s.promptTokens, ttft: s.firstTokenSeconds, tokensPerSecond: s.tokensPerSecond,
                      tokens: s.tokens, acceptance: s.acceptance, usedDraft: s.usedDraft)
        rows.append(row)
        print(String(format: "%@ run %d: prompt %d tokens, first token %.2f s, %.2f tokens/s (%d tokens), draft %@ kept %.0f%%",
                     name, r + 1, s.promptTokens, s.firstTokenSeconds, s.tokensPerSecond, s.tokens, s.usedDraft ? "on" : "off", s.acceptance * 100))
        fflush(stdout)
    }
    await engine.unload()
}

// MARK: Classifier

let photoSet: [(String, Bool)] = [
    ("Send me a picture of you at the beach", true),
    ("can I see what you're wearing right now?", true),
    ("Show me your new haircut", true),
    ("I'd love a photo of you in that blue jacket", true),
    ("pic please", true),
    ("Let me see you on the balcony with your coffee", true),
    ("What do you look like this morning? Snap one for me", true),
    ("Could you take a selfie in the garden?", true),
    ("I saw a photo of a cat today and laughed", false),
    ("Don't send any pictures right now, I'm at work", false),
    ("How was your day?", false),
    ("I took a picture of the sunset for my mom", false),
    ("The photographer at the wedding was great", false),
    ("Picture this: a whole weekend with no plans", false),
    ("I'm looking at old photos from the trip", false),
    ("Tell me about your morning", false),
]
let poseSet: [(String, Bool)] = [
    ("*leans against the doorframe and smiles at you*", true),
    ("I'm curled up on the couch with my feet tucked under me", true),
    ("Sitting cross-legged on the bed right now, hair still wet", true),
    ("*stretches her arms over her head and yawns*", true),
    ("I'm lying on the rug with my chin in my hands, listening", true),
    ("Standing at the window watching the rain", true),
    ("I think we should try the new place on Friday", false),
    ("That book sounds wonderful, tell me more", false),
    ("My sister always sits by the window when she reads", false),
    ("Haha, you always know how to make me laugh", false),
    ("The yoga teacher showed us a new pose today", false),
    ("I'm so proud of you for finishing the project", false),
]

struct Score: Codable { var set: String; var fastPathRight: Int; var modelRight: Int; var combinedRight: Int; var total: Int }
var scores: [Score] = []

func classify() async throws {
    ChatRunner.kvType = GGML_TYPE_Q8_0
    let engine = LLMEngine()
    _ = try await engine.prepare(modelURL: modelURL, sizeBytes: size(modelURL), temperature: 0.8, availableMemory: 0)
    var s = Score(set: "photo request", fastPathRight: 0, modelRight: 0, combinedRight: 0, total: photoSet.count)
    for (text, label) in photoSet {
        let fast = PhotoRequestClassifier.fastPath(text)
        let p = await engine.photoRequestProbability(message: text, herPrevious: nil)
        let model = PhotoRequestClassifier.decide(.ask, probability: p)
        let fastAnswer: Bool = fast == .yes
        let combined = PhotoRequestClassifier.decide(fast, probability: p)
        if fastAnswer == label { s.fastPathRight += 1 }
        if model == label { s.modelRight += 1 }
        if combined == label { s.combinedRight += 1 }
        print(String(format: "photo %@ p=%.2f fast=%@ -> %@ : %@", label ? "Y" : "N", p ?? -1, "\(fast)", combined ? "yes" : "no", text))
    }
    scores.append(s)
    var q = Score(set: "pose", fastPathRight: 0, modelRight: 0, combinedRight: 0, total: poseSet.count)
    for (text, label) in poseSet {
        let fast = PoseIntent.fastPath(text)
        let p = await engine.poseProbability(reply: text)
        let model = PoseIntent.decide(.ask, probability: p)
        let fastAnswer: Bool = fast == .yes
        let combined = PoseIntent.decide(fast, probability: p)
        if fastAnswer == label { q.fastPathRight += 1 }
        if model == label { q.modelRight += 1 }
        if combined == label { q.combinedRight += 1 }
        print(String(format: "pose %@ p=%.2f fast=%@ -> %@ : %@", label ? "Y" : "N", p ?? -1, "\(fast)", combined ? "yes" : "no", text))
    }
    scores.append(q)
    await engine.unload()
}

let mode = ProcessInfo.processInfo.environment["BENCH_MODE"] ?? "all"
do {
    if mode == "all" || mode == "speed" {
        try await run("before: f16 cache, no draft, full history", kv: GGML_TYPE_F16, draft: false, trim: false)
        try await run("q8_0 cache, no draft, full history", kv: GGML_TYPE_Q8_0, draft: false, trim: false)
        try await run("q8_0 cache, no draft, trimmed context", kv: GGML_TYPE_Q8_0, draft: false, trim: true)
        if draftURL != nil {
            try await run("after: q8_0 cache, draft, trimmed context", kv: GGML_TYPE_Q8_0, draft: true, trim: true)
        }
    }
    if mode == "all" || mode == "classify" { try await classify() }
} catch {
    print("BENCH FAILED: \(error)")
    exit(1)
}
struct Summary: Codable { var model: String; var rows: [Row]; var scores: [Score] }
let summary = Summary(model: modelURL.lastPathComponent, rows: rows, scores: scores)
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print("BENCH JSON")
print(String(decoding: try encoder.encode(summary), as: UTF8.self))

import Foundation
import Observation
import SwiftUI
import HopeCore

/// Stories waiting at a choice point, by story id. One file in Application Support/Hope with
/// complete file protection; an entry goes away when its story finishes or is deleted.
@MainActor
@Observable
final class StoryRunStore {
    static let shared = StoryRunStore()

    private(set) var runs: [String: StoryRun] = [:]
    /// Stories writing on from a pick right now (the reader shows progress).
    private(set) var writing: Set<UUID> = []

    private var fileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Hope", directoryHint: .isDirectory)
            .appending(path: "StoryRuns.json")
    }

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: StoryRun].self, from: data) {
            runs = saved
        }
    }

    func run(for id: UUID) -> StoryRun? { runs[id.uuidString] }

    func set(_ run: StoryRun?, for id: UUID) {
        runs[id.uuidString] = run
        persist()
    }

    func setWriting(_ on: Bool, _ id: UUID) {
        if on { writing.insert(id) } else { writing.remove(id) }
    }

    private func persist() {
        do {
            let folder = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(runs)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        } catch {
            EngineLog.add("story choices not saved: \(error)")
        }
    }
}

/// "What happens next?": his options at a choice point, as big buttons under the story. Tapping one
/// writes the next part (same chat model) and adds it to the story; if she was reading it aloud,
/// she reads on from the new part.
struct StoryChoicePanel: View {
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    let story: LiteratureStory
    let run: StoryRun
    var onAdded: (_ firstNewBlock: Int) -> Void
    @State private var error: String?
    @State private var darkWriting = false

    private var busy: Bool { StoryRunStore.shared.writing.contains(story.id) }

    var body: some View {
        VStack(spacing: 12) {
            Text("What happens next?")
                .font(.system(.title3, design: .serif).weight(.semibold))
            ForEach(run.pending, id: \.self) { option in
                Button {
                    choose(option)
                } label: {
                    Text(option)
                        .font(.body.weight(.medium))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .disabled(busy)
            }
            if busy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(chat.literatureNote ?? "Writing what happens next")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let error {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
        }
        .padding(.top, 28)
        .padding(.bottom, 24)
        .storyWritingScreen(isPresented: $darkWriting)
    }

    private func choose(_ option: String) {
        let reading = ReadAloudCenter.shared
        let resume = reading.storyID == story.id || reading.finishedStoryID == story.id
        let slower = reading.pace == .slower
        let id = story.id
        let blocksBefore = StoryLayout.blocks(story.body, title: story.title).count
        error = nil
        StoryRunStore.shared.setWriting(true, id)
        darkWriting = true
        Task {
            defer {
                StoryRunStore.shared.setWriting(false, id)
                darkWriting = false
            }
            do {
                let result = try await chat.continueStory(run, picked: option, slower: slower, body: story.body,
                                                          modelStore: modelStore, settings: settings)
                story.body = EroticLiterature.join([story.body, result.added])
                story.wordCount = EroticLiterature.wordCount(story.body)
                try? story.modelContext?.save()
                StoryRunStore.shared.set(result.run, for: id)
                onAdded(blocksBefore)
                if resume { ReadAloudCenter.shared.start(story, from: blocksBefore) }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Live pacing while she reads: big Slower, Hold and Keep going buttons, each acting the moment it's
/// tapped (Slower changes the playback rate at once; Hold pauses at the end of the sentence playing),
/// with a short line saying what the tap did. Headphone clicks do the same: one click holds (or keeps
/// going when held), two keep going, three slow down. No voice answers. `onCall` is the call screen's
/// white-on-dark look.
struct ReadingPaceBar: View {
    var onCall = false

    var body: some View {
        let reading = ReadAloudCenter.shared
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                paceButton("Slower", symbol: "tortoise.fill", on: reading.pace == .slower) { reading.slower() }
                paceButton(reading.holding ? "Holding…" : (reading.isPlaying ? "Hold" : "Paused"), symbol: "pause.fill",
                           on: reading.holding || !reading.isPlaying) {
                    reading.hold()
                }
                paceButton("Keep going", symbol: "play.fill", on: false) { reading.keepGoing() }
            }
            Text(reading.paceNote ?? stateLine(reading))
                .font(.caption)
                .foregroundStyle(onCall ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                .contentTransition(.opacity)
                .accessibilityAddTraits(.updatesFrequently)
        }
        .padding(.horizontal, onCall ? 0 : 16)
        .padding(.vertical, onCall ? 0 : 8)
        .background(onCall ? AnyShapeStyle(.clear) : AnyShapeStyle(.bar))
        .sensoryFeedback(.selection, trigger: reading.paceNote)
    }

    private func stateLine(_ reading: ReadAloudCenter) -> String {
        if reading.holding { return "Pausing after this sentence" }
        if !reading.isPlaying { return "Paused. Keep going reads on." }
        return reading.pace == .slower ? "Slower pace" : "Usual pace"
    }

    private func paceButton(_ title: String, symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.title2)
                Text(title).font(.footnote.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .foregroundStyle(onCall ? Color.white : Color.primary)
            .background(on ? Color.accentColor.opacity(onCall ? 0.55 : 0.25)
                           : (onCall ? Color.white.opacity(0.18) : Color.secondary.opacity(0.12)),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

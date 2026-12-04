import SwiftUI
import SwiftData
import HopeCore

/// Why a story was not kept. The words stay general: no story text.
enum StoryProblem: LocalizedError {
    case refused
    case unfinished
    case unavailable

    var errorDescription: String? {
        switch self {
        case .refused:
            "She can't write that. Everyone in a story is a fictional adult, and never a real person."
        case .unfinished:
            "She couldn't finish a story. Try again."
        case .unavailable:
            "Erotic literature is off. Turn it on in Settings."
        }
    }
}

/// Stories written in the Studio. They stay in the on-device store, with the comics and the chat.
struct LiteratureLibraryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \LiteratureStory.createdAt, order: .reverse) private var stories: [LiteratureStory]
    @State private var creating = false
    @State private var reading: LiteratureStory?

    var body: some View {
        List {
            if stories.isEmpty {
                ContentUnavailableView(
                    "No stories yet",
                    systemImage: "text.book.closed",
                    description: Text("Ask for one. She writes an original story of about a five-minute read. Everyone in it is a fictional adult.")
                )
            }
            ForEach(stories) { story in
                Button { reading = story } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(story.title.isEmpty ? "Story" : story.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("\(story.wordCount.formatted()) words · \(EroticLiterature.readingMinutes(story.wordCount)) min · \(story.createdAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .onDelete { offsets in
                for index in offsets {
                    context.delete(stories[index])
                }
                try? context.save()
            }
        }
        .navigationTitle("Erotic literature")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { creating = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New story")
            }
        }
        .sheet(isPresented: $creating) {
            LiteratureComposeView { story in
                creating = false
                reading = story
            }
        }
        .navigationDestination(item: $reading) { story in
            LiteratureReader(story: story)
        }
    }
}

/// He types what the story is about. The chat model writes it on this phone.
private struct LiteratureComposeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    var onDone: (LiteratureStory) -> Void

    @State private var request = ""
    @State private var job: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What the story is about", text: $request, axis: .vertical)
                        .lineLimit(3...8)
                        .disabled(job != nil)
                } footer: {
                    Text("About a five-minute read (around 1,150 words), written on this phone. Everyone in it is a fictional adult, never a real person. It stays inside Hope. You can close this page; the finished story is saved in the list.")
                }
                if let note = chat.literatureNote {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(note)
                        }
                    }
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(.orange)
                    }
                }
                Section {
                    Button(job == nil ? "Write the story" : "Stop") {
                        if job != nil {
                            job?.cancel()
                            job = nil
                            return
                        }
                        start()
                    }
                    .disabled(job == nil && request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("New story")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func start() {
        guard FeatureFlags.eroticLiteratureOn else {
            error = StoryProblem.unavailable.localizedDescription
            return
        }
        guard case .ready = modelStore.state else {
            error = "Her chat model isn't on this phone yet."
            return
        }
        let ask = request
        error = nil
        job = Task {
            do {
                let written = try await chat.writeStory(request: ask, modelStore: modelStore, settings: settings)
                guard !Task.isCancelled, FeatureFlags.eroticLiteratureOn else { return }
                let story = LiteratureStory(
                    title: written.title,
                    request: ask.trimmingCharacters(in: .whitespacesAndNewlines),
                    body: written.body
                )
                context.insert(story)
                do {
                    try context.save()
                } catch {
                    context.delete(story)
                    throw error
                }
                job = nil
                onDone(story)
            } catch is CancellationError {
                job = nil
            } catch {
                self.error = error.localizedDescription
                job = nil
            }
        }
    }
}

/// One saved story, read inside Hope. Nothing is exported.
struct LiteratureReader: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let story: LiteratureStory
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("\(story.wordCount.formatted()) words · about a \(EroticLiterature.readingMinutes(story.wordCount))-minute read")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !story.request.isEmpty {
                    Text(story.request)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(story.body)
                    .font(.body)
                    .textSelection(.enabled)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(story.title.isEmpty ? "Story" : story.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .destructiveAction) {
                Button("Delete", role: .destructive) { confirmDelete = true }
            }
        }
        .confirmationDialog("Delete this story?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                context.delete(story)
                try? context.save()
                dismiss()
            }
        }
    }
}

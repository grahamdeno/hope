import SwiftUI
import SwiftData
import HopeCore

/// Edit a story's title and text: his own pasted or imported ones, and hers. Saved only when he
/// taps Save; Cancel keeps it as it was. The text is kept exactly as he types it.
struct StoryEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let story: LiteratureStory
    var onSaved: () -> Void

    @State private var title: String
    @State private var text: String
    @State private var confirmDiscard = false

    init(story: LiteratureStory, onSaved: @escaping () -> Void) {
        self.story = story
        self.onSaved = onSaved
        _title = State(initialValue: story.title)
        _text = State(initialValue: story.body)
    }

    private var changed: Bool { title != story.title || text != story.body }
    private var canSave: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextField("Title", text: $title)
                    .font(.system(.title3, design: .serif).weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                Divider()
                TextEditor(text: $text)
                    .font(.system(.body, design: .serif))
                    .padding(.horizontal, 12)
                HStack {
                    Spacer()
                    Text("\(EroticLiterature.wordCount(text).formatted()) words")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .navigationTitle("Edit story")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if changed { confirmDiscard = true } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!changed || !canSave)
                }
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { dismiss() }
            }
            .interactiveDismissDisabled(changed)
        }
    }

    private func save() {
        // A reading of this story stops, so she never reads the old text.
        if ReadAloudCenter.shared.storyID == story.id { ReadAloudCenter.shared.stop() }
        story.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        story.body = text
        story.wordCount = EroticLiterature.wordCount(text)
        let paragraphs = StoryLayout.blocks(story.body, title: story.title).count
        story.readParagraph = min(story.readParagraph, max(paragraphs - 1, 0))
        try? story.modelContext?.save()
        onSaved()
        dismiss()
    }
}

import SwiftUI
import SwiftData
import HopeCore

/// Library > Add from link: a story's web address (pasted, or typed). On Add, its pages are fetched on the phone
/// and joined into one plain book on her shelf, with the title and author from the page (`StoryLinkImport`).
/// Kept as it is, with no content screening; it can be edited afterwards like any shelf story.
struct AddFromLinkView: View {
    let onSaved: (LiteratureStory) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var working: String?
    @State private var problem: String?
    @State private var task: Task<Void, Never>?

    private var url: URL? { LinkPage.readableURL(link) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Story link", text: $link)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(add)
                        .disabled(working != nil)
                    PasteButton(payloadType: String.self) { strings in
                        guard let first = strings.first else { return }
                        Task { @MainActor in
                            link = ShareLinkText.first(in: first) ?? first
                            problem = nil
                        }
                    }
                    .labelStyle(.titleAndIcon)
                    .disabled(working != nil)
                } footer: {
                    Text("Hope opens that story's pages on this phone (page 2, 3 and on) and keeps just the story as one book, with its title and author. From Safari you can also use Share > Hope.")
                }
                if let working {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(working).foregroundStyle(.secondary)
                        }
                    }
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(.red).font(.footnote) }
                }
            }
            .navigationTitle("Add from link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        task?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: add).disabled(url == nil || working != nil)
                }
            }
            .interactiveDismissDisabled(working != nil)
        }
    }

    private func add() {
        guard let url, working == nil else { return }
        problem = nil
        working = "Opening the story…"
        task = Task { @MainActor in
            let outcome = await StoryLinkImport.run(url, context: context) { line in working = line }
            working = nil
            guard !Task.isCancelled else { return }
            switch outcome {
            case .saved(let story): onSaved(story)
            case .failed(let message): problem = message
            }
        }
    }
}

/// The first web link in pasted text (a copied link sometimes comes with words around it).
enum ShareLinkText {
    static func first(in text: String) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        return detector.firstMatch(in: text, options: [], range: range)?.url?.absoluteString
    }
}

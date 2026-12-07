import SwiftUI
import SwiftData
import HopeCore

/// Library > Add from link: a story's or a comic gallery's web address (pasted, or typed). On Add, its pages are
/// fetched on the phone and kept on her shelf: a story as one plain book with its title and author, a gallery as a
/// comic for the comic reader (`LibraryLinkImport`). A story can be edited afterwards like any shelf story.
struct AddFromLinkView: View {
    let onSaved: (LiteratureStory) -> Void
    var onComic: (Comic) -> Void = { _ in }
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
                    TextField("Story or comic link", text: $link)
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
                    Text("Hope opens the pages on this phone (page 2, 3 and on). A story becomes one book with its title and author; a comic gallery becomes a comic with its pages in order. From Safari you can also use Share > Hope.")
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
        working = "Opening the page…"
        task = Task { @MainActor in
            let outcome = await LibraryLinkImport.run(url, context: context) { line in working = line }
            working = nil
            guard !Task.isCancelled else { return }
            switch outcome {
            case .story(let story): onSaved(story)
            case .comic(let comic): onComic(comic)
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

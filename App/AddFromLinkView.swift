import SwiftUI
import SwiftData
import HopeCore

/// Library > Add from link: a story's or a comic gallery's web address (pasted, or typed). Add hands it to the link
/// queue (`FoundMediaCenter.addToLibrary`) and closes at once: the pages are fetched on the phone while he does
/// other things, even outside Hope (background time, and it carries on when he's back). A story becomes one plain
/// book with its title and author, a gallery a comic for the comic reader (`LibraryLinkImport`).
struct AddFromLinkView: View {
    let onQueued: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""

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
                    PasteButton(payloadType: String.self) { strings in
                        guard let first = strings.first else { return }
                        Task { @MainActor in link = ShareLinkText.first(in: first) ?? first }
                    }
                    .labelStyle(.titleAndIcon)
                } footer: {
                    Text("Hope opens the pages on this phone (page 2, 3 and on) while you do other things, even if you leave the app. A story becomes one book with its title and author; a comic gallery becomes a comic with its pages in order. From Safari you can also use Share > Hope.")
                }
            }
            .navigationTitle("Add from link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: add).disabled(url == nil)
                }
            }
        }
    }

    private func add() {
        guard let url else { return }
        FoundMediaCenter.shared.addToLibrary(url, context: context)
        onQueued()
    }
}

/// While links are being added to her library: what's happening, a short "Added" note, or why one didn't work.
struct LibraryLinkStatus: View {
    private var center: FoundMediaCenter { .shared }

    var body: some View {
        Group {
            if center.libraryJobs > 0, let working = center.working {
                Label(center.libraryJobs > 1 ? "\(working) (\(center.libraryJobs) links)" : working, systemImage: "link")
                    .foregroundStyle(.secondary)
            } else if let note = center.savedNote {
                Label(note, systemImage: "checkmark").foregroundStyle(.secondary)
            } else if let failure = center.failure {
                HStack(alignment: .firstTextBaseline) {
                    Text(failure).foregroundStyle(.red)
                    Spacer()
                    Button("OK") { center.dismissFailure() }.bold()
                }
            }
        }
        .font(.footnote)
        .lineLimit(2)
        .padding(.horizontal, 16)
        .animation(.default, value: center.working)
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

import SwiftUI
import SwiftData
import PDFKit
import UniformTypeIdentifiers
import HopeCore

/// Brings his own books into the Literature shelf: PDF (text pulled out with PDFKit on the phone), EPUB and
/// TXT, DRM-free, picked from Files. The file is read once and only its text is kept, in the on-device store.
/// The adult-only rule applies: flagged passages are left out, and a book with many is not kept.
@MainActor
enum BookImporter {
    static let types: [UTType] = [.pdf, .epub, .plainText]

    enum Outcome {
        case saved(LiteratureStory, leftOut: Int)
        case failed(String)
    }

    static func importFile(_ url: URL, context: ModelContext) async -> Outcome {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        let result = await Task.detached(priority: .userInitiated) { () -> Result<LibraryImport.Book, Error> in
            do {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= LibraryImport.maxFileBytes else { throw LibraryImport.Problem.tooBig }
                switch ext {
                case "pdf":
                    guard let document = PDFDocument(url: url) else { throw LibraryImport.Problem.notABook }
                    if document.isLocked { throw LibraryImport.Problem.notABook }
                    var pages: [String] = []
                    var total = 0
                    for index in 0..<document.pageCount {
                        guard let text = document.page(at: index)?.string else { continue }
                        pages.append(text)
                        total += text.count
                        if total > LibraryImport.maxCharacters { break }
                    }
                    let attributes = document.documentAttributes ?? [:]
                    let title = attributes[PDFDocumentAttribute.titleAttribute] as? String ?? ""
                    let author = attributes[PDFDocumentAttribute.authorAttribute] as? String ?? ""
                    return .success(try LibraryImport.finish(title: title, author: author, text: pages.joined(separator: "\n\n"), fallbackTitle: name))
                case "epub":
                    let data = try Data(contentsOf: url)
                    let book = try LibraryImport.epub(data)
                    return .success(try LibraryImport.finish(title: book.title, author: book.author, text: book.text, fallbackTitle: name))
                default:
                    let data = try Data(contentsOf: url)
                    return .success(try LibraryImport.finish(title: "", author: "", text: LibraryImport.text(fromTXT: data), fallbackTitle: name))
                }
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let book):
            return save(book, source: ext == "pdf" || ext == "epub" ? ext : "txt", context: context)
        case .failure(let error):
            return .failed(message(for: error, pdf: ext == "pdf"))
        }
    }

    static func save(_ book: LibraryImport.Book, source: String, context: ModelContext) -> Outcome {
        let story = LiteratureStory(title: book.title, request: "", body: book.text)
        story.author = book.author
        story.source = source
        context.insert(story)
        do {
            try context.save()
            return .saved(story, leftOut: book.leftOut)
        } catch {
            context.delete(story)
            return .failed("Hope couldn't save that book.")
        }
    }

    static func message(for error: Error, pdf: Bool) -> String {
        switch error as? LibraryImport.Problem {
        case .tooBig: return "That file is too big (over 60 MB)."
        case .noText:
            return pdf ? "This PDF has no text to read. It's probably scanned pages (pictures of text), which Hope can't read yet."
                       : "Hope couldn't find any text in that file."
        case .refused: return "Hope won't keep this book: it has passages that put a minor in a sexual context."
        case .notABook, .none: return "Hope couldn't open that file. It needs to be a DRM-free PDF, EPUB or text file."
        }
    }
}

/// Search Project Gutenberg's public-domain books and add one to the shelf.
struct ClassicsSearchView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    var onAdded: (LiteratureStory) -> Void

    @State private var query = ""
    @State private var results: [LibraryImport.GutendexPage.Work] = []
    @State private var searching = false
    @State private var adding: Int?
    @State private var note: String?

    var body: some View {
        NavigationStack {
            List {
                if let note {
                    Section { Text(note).font(.footnote).foregroundStyle(.orange) }
                }
                Section {
                    ForEach(results) { work in
                        Button {
                            add(work)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(work.title ?? "Untitled").font(.subheadline).foregroundStyle(.primary)
                                    if !work.author.isEmpty {
                                        Text(work.author).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if adding == work.id { ProgressView() }
                            }
                        }
                        .disabled(adding != nil)
                    }
                    if searching { ProgressView() }
                } footer: {
                    Text("Public-domain books from Project Gutenberg. Search sends only the words you type; the book's text is downloaded once when you tap it and kept inside Hope.")
                }
            }
            .searchable(text: $query, prompt: "Title, author or subject")
            .onSubmit(of: .search) {
                searching = true
                note = nil
                Task {
                    results = await GutenbergFetch.search(query)
                    searching = false
                    if results.isEmpty { note = "No books found." }
                }
            }
            .navigationTitle("Find a classic")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }

    private func add(_ work: LibraryImport.GutendexPage.Work) {
        adding = work.id
        note = nil
        Task {
            defer { adding = nil }
            guard let text = await GutenbergFetch.text(of: work) else {
                note = "Couldn't download that book. Try again later."
                return
            }
            let title = work.title ?? "Untitled"
            let author = work.author
            let finished = await Task.detached(priority: .userInitiated) { () -> Result<LibraryImport.Book, Error> in
                do { return .success(try LibraryImport.finish(title: title, author: author, text: text, fallbackTitle: title)) } catch { return .failure(error) }
            }.value
            switch finished {
            case .success(let book):
                if case .saved(let story, _) = BookImporter.save(book, source: "gutenberg", context: context) {
                    onAdded(story)
                } else {
                    note = "Hope couldn't save that book."
                }
            case .failure(let error):
                note = BookImporter.message(for: error, pdf: false)
            }
        }
    }
}

/// Paste a story onto her shelf: a title and the text, kept only in the on-device store. The same
/// adult-only rule as an imported book, and paragraphs naming anyone on his "Never mention" list are left out
/// (`LibraryImport.pasted`). She can read it aloud like any book on the shelf.
struct PasteStoryView: View {
    let onSaved: (LiteratureStory, Int) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title (optional)", text: $title)
                }
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 260)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("Paste the story here").foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                    PasteButton(payloadType: String.self) { strings in
                        guard let first = strings.first else { return }
                        Task { @MainActor in text = first }
                    }
                    .labelStyle(.titleAndIcon)
                } footer: {
                    Text("Kept only on this phone. Blank lines start new paragraphs.")
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(.red).font(.footnote) }
                }
            }
            .navigationTitle("Paste a story")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func save() {
        do {
            let book = try LibraryImport.pasted(title: title, text: text)
            switch BookImporter.save(book, source: "pasted", context: context) {
            case .saved(let story, let leftOut): onSaved(story, leftOut)
            case .failed(let message): problem = message
            }
        } catch let error as LibraryImport.Problem where error == .noText {
            problem = "There's not enough text to keep (it needs a few words, and paragraphs that name someone on your Never mention list are left out)."
        } catch {
            problem = BookImporter.message(for: error, pdf: false)
        }
    }
}

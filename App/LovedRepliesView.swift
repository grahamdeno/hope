import SwiftData
import SwiftUI
import HopeCore

/// Replies you loved (her Info sheet > Between you two): every reply and photo of hers he hearted
/// (double-tap a bubble, or Heart in its long-press menu). A heart only, never a thumbs down (his
/// call), so nothing he mostly likes is trained away. Hearted replies already steer her: the closest
/// one goes into her hidden turn note as a voice to match, and hearted photos lean future photos.
/// Export for training writes them as chat conversations (`LovedExport`, one JSON line each, with the
/// system prompt she reads today) for the next retrain of her chat model, handed only to the share
/// sheet when he taps it; the file is temporary and deleted when the sheet closes.
struct LovedRepliesView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Query(filter: #Predicate<ChatMessage> { $0.hearted && $0.isSetup == false },
           sort: \ChatMessage.createdAt, order: .reverse) private var hearted: [ChatMessage]
    @State private var shareFile: DiagnosticsFile?
    @State private var note: String?
    @State private var working = false

    private var loved: [ChatMessage] { hearted.filter { $0.role == .assistant && $0.foundKindRaw == nil } }

    var body: some View {
        List {
            Section {
                Button {
                    export()
                } label: {
                    HStack {
                        Label("Export for training", systemImage: "square.and.arrow.up")
                        Spacer()
                        if working { ProgressView() }
                    }
                }
                .disabled(working || loved.isEmpty)
            } footer: {
                Text("Each heart becomes one practice conversation for her next retrain: the few messages before it, then her reply. Your hearts already steer her now; this is for making the change stick.")
                    .sheetNote()
            }

            if loved.isEmpty {
                Section {
                    Text("Double-tap any reply or photo of hers to heart it.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(loved) { message in
                        LovedRow(message: message)
                            .swipeActions {
                                Button("Remove heart", systemImage: "heart.slash", role: .destructive) {
                                    chat.toggleHeart(message, context: context)
                                }
                            }
                    }
                } header: {
                    Text(loved.count == 1 ? "1 heart" : "\(loved.count) hearts").sheetHeading()
                }
            }
        }
        .navigationTitle("Replies you loved")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $shareFile) { file in
            DiagnosticsShareSheet(url: file.url) { shareFile = nil }
        }
        .alert(note ?? "", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    private func export() {
        working = true
        defer { working = false }
        let file = chat.lovedTrainingFile(context: context)
        guard file.count > 0 else {
            note = "None of your hearts has a message from you before it yet, so there's nothing to export."
            return
        }
        do {
            shareFile = DiagnosticsFile(url: try Self.write(file.text))
        } catch {
            note = "Couldn't make the file: \(error.localizedDescription)"
        }
    }

    /// A temporary file with complete protection; the share sheet deletes it when it closes.
    static func write(_ text: String) throws -> URL {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "loved-export", directoryHint: .isDirectory)
        // An export left behind (the app closed with the sheet open) goes first.
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        let url = folder.appending(path: "loved-\(day.string(from: Date())).jsonl")
        try Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
}

/// One hearted reply: her words, or a small picture with her caption.
private struct LovedRow: View {
    let message: ChatMessage
    @State private var thumb: UIImage?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let name = message.imageFileName {
                Theme.surfaceRaised
                    .frame(width: 56, height: 56)
                    .overlay { if let thumb { Image(uiImage: thumb).resizable().scaledToFill() } }
                    .clipShape(.rect(cornerRadius: 8))
                    .task(id: name) {
                        let url = Storage.imagesDirectory.appending(path: name)
                        thumb = await Task.detached(priority: .utility) {
                            UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 112, height: 112))
                        }.value
                    }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(message.text.isEmpty ? "Photo" : message.text)
                    .lineLimit(6)
                Text(message.createdAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

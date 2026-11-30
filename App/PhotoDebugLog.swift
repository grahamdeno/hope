import SwiftUI
import HopeCore

/// The last photo prompts exactly as they went to the image model, so framing can be checked.
/// On this phone only: a protected file inside Hope, never sent or shared, cleared with Clear.
struct PhotoDebugEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    let model: String
    let framing: String
    let request: String
    let prompt: String
    let negative: String
    let start: String
    let steps: Int
    let size: Int
}

enum PhotoDebugLog {
    static let limit = 20
    private static var url: URL { Storage.directory.appending(path: "photo-prompts.json") }

    static func entries() -> [PhotoDebugEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([PhotoDebugEntry].self, from: data)) ?? []
    }

    static func add(_ entry: PhotoDebugEntry) {
        var all = entries()
        all.insert(entry, at: 0)
        if all.count > limit { all = Array(all.prefix(limit)) }
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        Storage.protect(url)
    }

    static func clear() { try? FileManager.default.removeItem(at: url) }
}

struct PhotoDebugView: View {
    @State private var entries = PhotoDebugLog.entries()
    @AppStorage("detailWords") private var detailWords = ""

    var body: some View {
        List {
            Section {
                TextField("More body-part words, comma separated", text: $detailWords, axis: .vertical)
            } header: {
                Text("Detail shots")
            } footer: {
                Text("Naming one of these in a photo request frames the photo on it, with some of her around it. Built in: \(ImagePrompt.detailParts.joined(separator: ", ")). Say \"closer\" or \"zoom out\" after a photo to take it again tighter or wider.")
            }
            Section {
                if entries.isEmpty { Text("No photos yet.").foregroundStyle(.secondary) }
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                        Text("\(entry.framing) · \(entry.start) · \(entry.steps) steps · \(entry.size) px · \(entry.model)").font(.caption.bold())
                        if !entry.request.isEmpty { Text("Asked: \(entry.request)").font(.caption) }
                        Text("Prompt: \(entry.prompt)").font(.caption.monospaced()).textSelection(.enabled)
                        Text("Negative: \(entry.negative)").font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Last photo prompts")
            } footer: {
                Text("Kept on this phone only, inside Hope, for checking how photos are framed.")
            }
        }
        .navigationTitle("Photo prompts")
        .toolbar {
            Button("Clear", role: .destructive) {
                PhotoDebugLog.clear()
                entries = []
            }
            .disabled(entries.isEmpty)
        }
    }
}

import SwiftUI
import HopeCore

/// The last photo prompts exactly as they went to the image model, with what happened to each
/// (`PhotoDebugEntry`, HopeCore). On this phone only: a protected file inside Hope, cleared with Clear.
/// It leaves the phone only inside the diagnostics zip he shares himself (`PhotoDiagnosticsExport`).
enum PhotoDebugLog {
    static let limit = 30
    private static let lock = NSLock()
    private static var url: URL { Storage.directory.appending(path: "photo-prompts.json") }

    static func entries() -> [PhotoDebugEntry] {
        lock.withLock { read() }
    }

    private static func read() -> [PhotoDebugEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([PhotoDebugEntry].self, from: data)) ?? []
    }

    private static func write(_ all: [PhotoDebugEntry]) {
        guard let data = try? JSONEncoder().encode(all) else { return }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
        } catch {
            // Locked (a photo that finished in the background): written so it can be made now.
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
        Storage.protect(url)
    }

    static func add(_ entry: PhotoDebugEntry) {
        var entry = entry
        if entry.build == nil { entry.build = PhotoDiagnosticsExport.buildLine }
        lock.withLock {
            var all = read()
            all.insert(entry, at: 0)
            if all.count > limit {
                for gone in all.suffix(from: limit) { removeImage(gone.id) }
                all = Array(all.prefix(limit))
            }
            write(all)
        }
    }

    /// Fills in what is known only later (timing, heat, the adult check).
    static func update(_ id: UUID?, _ change: (inout PhotoDebugEntry) -> Void) {
        guard let id else { return }
        lock.withLock {
            var all = read()
            guard let index = all.firstIndex(where: { $0.id == id }) else { return }
            change(&all[index])
            write(all)
        }
    }

    static func entry(_ id: UUID?) -> PhotoDebugEntry? {
        guard let id else { return nil }
        return entries().first { $0.id == id }
    }

    static func clear() {
        for entry in entries() { removeImage(entry.id) }
        lock.withLock { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Picture copies

    /// A copy of the finished picture, inside Hope's Images folder with the same protection as her
    /// photos. Only a copy whose adult check passed ever goes into a zip.
    static func imageURL(_ id: UUID) -> URL { Storage.imagesDirectory.appending(path: "diag-\(id.uuidString).jpg") }

    static func saveImage(_ image: CGImage, id: UUID?) {
        guard let id, let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.88) else { return }
        try? Storage.writePicture(data, to: imageURL(id))
    }

    static func removeImage(_ id: UUID) { try? FileManager.default.removeItem(at: imageURL(id)) }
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
                        Text("Seed \(entry.seed.map(String.init) ?? "-") · face \(entry.faceDetail == true ? "on" : "off") · hand \(entry.handDetail == true ? "on" : "off") · ready \(entry.readySeconds.map { "\(Int($0)) s" } ?? "-") · adult check \(entry.adultCheck ?? "not run")")
                            .font(.caption2).foregroundStyle(.secondary)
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
            PhotoDiagnosticsShareButton(compact: true)
            Button("Clear", role: .destructive) {
                PhotoDebugLog.clear()
                entries = []
            }
            .disabled(entries.isEmpty)
        }
    }
}

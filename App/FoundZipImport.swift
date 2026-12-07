import Foundation
import SwiftData
import HopeCore

/// Found > ⋯ > Import a zip (his request): every video, GIF and picture in the zips he picks is
/// saved to Found the same way as a file shared to Hope (`FoundMediaFetch.saveShared`), quietly,
/// with nothing in the chat. The zip is read memory-mapped from where Files keeps it and is never
/// copied whole; each entry goes through Hope's own temporary folder. No content screening (his rule).
@MainActor
enum FoundZipImport {
    struct Result { var added = 0; var failed = 0 }

    static func run(_ urls: [URL], context: ModelContext, progress: @escaping (Int, Int) -> Void) async -> Result {
        var result = Result()
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url, options: .alwaysMapped),
                  let entries = try? ZipMediaImport.list(data) else { result.failed += 1; continue }
            for (index, entry) in entries.enumerated() {
                progress(index + 1, entries.count)
                let temp = FoundMediaFetch.tempDirectory.appending(path: "\(UUID().uuidString).\(ZipMediaImport.fileExtension(entry))")
                let saved: FoundMediaFetch.Saved? = await Task.detached(priority: .userInitiated) {
                    guard let bytes = ZipMediaImport.bytes(entry, in: data), (try? bytes.write(to: temp)) != nil else { return nil }
                    defer { try? FileManager.default.removeItem(at: temp) }
                    return try? await FoundMediaFetch.saveShared(file: temp)
                }.value
                if let saved {
                    FoundLibrary.shared.add([saved], source: nil, context: context)
                    result.added += 1
                } else {
                    result.failed += 1
                }
            }
        }
        return result
    }
}

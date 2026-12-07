import Foundation

/// Found > ⋯ > Import a zip (his request: the clips made from her stills come back as zips of
/// hundreds of videos, too many to share one at a time). Lists the videos, GIFs and pictures in a
/// zip; each is saved the same way as a file he shares to Hope. No content screening (his rule: what
/// he brings in is kept as it is).
public enum ZipMediaImport {
    public static let extensions: Set<String> = ["mp4", "mov", "m4v", "gif", "png", "jpg", "jpeg", "webp", "heic"]

    public struct Entry: Sendable {
        public let name: String
        let raw: ZipDirectory.Entry
    }

    /// Media entries in archive order, each at most Found's video cap. Damaged or unsafe paths are left out.
    public static func list(_ data: Data, maxEntryBytes: Int = FoundMedia.maxVideoBytes) throws -> [Entry] {
        try ZipDirectory.files(data, maxEntryBytes: maxEntryBytes).compactMap { entry in
            let base = entry.name.split(separator: "/").last.map(String.init) ?? entry.name
            guard !base.hasPrefix("."), let dot = base.lastIndex(of: ".") else { return nil }
            let ext = base[base.index(after: dot)...].lowercased()
            return extensions.contains(ext) ? Entry(name: entry.name, raw: entry) : nil
        }
    }

    /// The entry's bytes, checked against its checksum; nil when damaged.
    public static func bytes(_ entry: Entry, in data: Data) -> Data? {
        ZipDirectory.bytes(entry.raw, in: data)
    }

    /// The file extension to save it under (lowercased).
    public static func fileExtension(_ entry: Entry) -> String {
        (entry.name as NSString).pathExtension.lowercased()
    }
}

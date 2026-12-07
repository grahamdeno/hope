import Foundation
import HopeCore

/// Her > ⋯ > Import a zip (his request: the clips made from her stills go to her own album, not
/// Found). Every video, GIF and picture in the zips he picks from Files goes into Her
/// (`HerAlbum`, Images/HerAlbum, complete file protection), where the video call's slideshow shows
/// them (videos muted). The zip is read memory-mapped and never copied whole. No network and no
/// content screening (his rule for what he brings in).
@MainActor
enum HerAlbumZipImport {
    struct Result { var added = 0; var failed = 0 }

    static func run(_ urls: [URL], progress: @escaping (Int, Int) -> Void) async -> Result {
        var result = Result()
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url, options: .alwaysMapped),
                  let entries = try? ZipMediaImport.list(data) else { result.failed += 1; continue }
            for (index, entry) in entries.enumerated() {
                progress(index + 1, entries.count)
                let ext = ZipMediaImport.fileExtension(entry)
                let ok: Bool = await Task.detached(priority: .userInitiated) {
                    guard let bytes = ZipMediaImport.bytes(entry, in: data) else { return false }
                    return HerAlbum.isVideoExtension(ext) ? HerAlbum.addVideo(bytes, ext: ext) : HerAlbum.add(bytes)
                }.value
                if ok { result.added += 1 } else { result.failed += 1 }
            }
        }
        return result
    }
}

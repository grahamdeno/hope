import Foundation
import ImageIO
import HopeCore

/// Downloads the page pictures of a comic he adds from a web gallery (`LibraryLinkImport`), only when he taps Add:
/// plain GETs, https only, ephemeral session, no cookies, each picture size-capped, three at a time, in page order.
/// The gallery page's address goes along as the Referer (galleries refuse pictures without it); nothing about him is
/// sent. Pictures are kept only in Application Support/Hope/Images with complete file protection, never in Photos.
enum ComicLinkFetch {
    /// Most bytes kept for one comic.
    static let maxTotalBytes = 1_000 * 1024 * 1024

    /// The saved file names, in page order (pictures that failed are left out).
    static func downloadAll(_ urls: [URL], referer: URL, progress: @escaping @MainActor (Int, Int) -> Void) async -> [String] {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var names: [String] = []
        var total = 0
        var index = 0
        while index < urls.count, !Task.isCancelled {
            let chunk = Array(urls[index..<min(index + 3, urls.count)])
            let results = await withTaskGroup(of: (Int, String?, Int).self) { group in
                for (offset, url) in chunk.enumerated() {
                    group.addTask { 
                        guard let (data, ext) = await image(url, referer: referer, session: session),
                              let name = try? save(data, ext: ext) else { return (offset, nil, 0) }
                        return (offset, name, data.count)
                    }
                }
                var out: [(Int, String?, Int)] = []
                for await result in group { out.append(result) }
                return out.sorted { $0.0 < $1.0 }
            }
            for (_, name, bytes) in results {
                guard let name else { continue }
                names.append(name)
                total += bytes
            }
            index += chunk.count
            await progress(min(index, urls.count), urls.count)
            if total >= maxTotalBytes { break }
        }
        return names
    }

    static func image(_ url: URL, referer: URL, session: URLSession) async -> (Data, String)? {
        guard url.scheme == "https" else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        request.setValue(StoryLinkFetch.agent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/webp,image/png,image/jpeg,image/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200, response.url?.scheme == "https",
              !data.isEmpty, data.count <= ComicLink.maxImageBytes else { return nil }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard type.isEmpty || type.hasPrefix("image/") || type.contains("octet-stream") else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width >= 200 else { return nil }
        let ext: String
        switch true {
        case type.contains("png"): ext = "png"
        case type.contains("webp"): ext = "webp"
        case type.contains("gif"): ext = "gif"
        case type.contains("avif"): ext = "avif"
        case type.contains("jpeg"), type.contains("jpg"): ext = "jpg"
        default:
            let fromURL = url.pathExtension.lowercased()
            ext = ComicLink.imageExtensions.contains(fromURL) ? fromURL : "jpg"
        }
        return (data, ext)
    }

    static func save(_ data: Data, ext: String) throws -> String {
        let name = "comic-\(UUID().uuidString).\(ext)"
        try data.write(to: Storage.imagesDirectory.appending(path: name), options: [.atomic, .completeFileProtection])
        return name
    }

    static func remove(_ names: [String]) {
        for name in names { try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name)) }
    }
}

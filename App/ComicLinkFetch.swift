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

    /// The saved file names, in page order. A picture that isn't there is left out; one that couldn't be fetched
    /// just now (lost connection, or iOS stopped Hope after he left) stops the download with `interrupted`, so the
    /// comic is never saved with pages missing for that reason.
    static func downloadAll(_ urls: [URL], referer: URL,
                            progress: @escaping @MainActor (Int, Int) -> Void) async -> (names: [String], interrupted: Bool) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var names: [String] = []
        var total = 0
        var index = 0
        while index < urls.count {
            if Task.isCancelled { return (names, true) }
            let chunk = Array(urls[index..<min(index + 3, urls.count)])
            let results = await withTaskGroup(of: (Int, Picture).self) { group in
                for (offset, url) in chunk.enumerated() {
                    group.addTask { (offset, await picture(url, referer: referer, session: session)) }
                }
                var out: [(Int, Picture)] = []
                for await result in group { out.append(result) }
                return out.sorted { $0.0 < $1.0 }
            }
            for (_, result) in results {
                switch result {
                case .saved(let name, let bytes):
                    names.append(name)
                    total += bytes
                case .gone:
                    continue
                case .transient:
                    // Keep this chunk's saved pictures in `names` so the caller removes them with the rest.
                    for case (_, .saved(let name, _)) in results where !names.contains(name) { names.append(name) }
                    return (names, true)
                }
            }
            index += chunk.count
            await progress(min(index, urls.count), urls.count)
            if total >= maxTotalBytes { break }
        }
        return (names, false)
    }

    enum Picture: Sendable {
        case saved(String, Int)
        case transient
        case gone
    }

    /// One picture, tried again after a passing failure, then saved.
    static func picture(_ url: URL, referer: URL, session: URLSession) async -> Picture {
        for attempt in 1...LinkQueue.attempts {
            if Task.isCancelled { return .transient }
            switch await image(url, referer: referer, session: session) {
            case .image(let data, let ext):
                guard let name = try? save(data, ext: ext) else { return .transient }
                return .saved(name, data.count)
            case .gone:
                return .gone
            case .transient:
                if attempt < LinkQueue.attempts {
                    try? await Task.sleep(for: .seconds(LinkQueue.retryDelay(attempt: attempt)))
                }
            }
        }
        return .transient
    }

    enum Fetched: Sendable {
        case image(Data, String)
        case transient
        case gone
    }

    static func image(_ url: URL, referer: URL, session: URLSession) async -> Fetched {
        guard url.scheme == "https" else { return .gone }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        request.setValue(StoryLinkFetch.agent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/webp,image/png,image/jpeg,image/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            return LinkQueue.isTransient(error) ? .transient : .gone
        }
        guard let http = response as? HTTPURLResponse else { return .gone }
        switch LinkQueue.classify(status: http.statusCode) {
        case .transient: return .transient
        case .gone: return .gone
        case .ok: break
        }
        guard response.url?.scheme == "https", !data.isEmpty, data.count <= ComicLink.maxImageBytes else { return .gone }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard type.isEmpty || type.hasPrefix("image/") || type.contains("octet-stream") else { return .gone }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width >= 200 else { return .gone }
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
        return .image(data, ext)
    }

    static func save(_ data: Data, ext: String) throws -> String {
        let name = "comic-\(UUID().uuidString).\(ext)"
        // Written so it works with the phone locked too (protected fully as soon as he's back).
        try Storage.writePicture(data, to: Storage.imagesDirectory.appending(path: name))
        return name
    }

    static func remove(_ names: [String]) {
        for name in names { try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name)) }
    }
}

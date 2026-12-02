import Foundation
import HopeCore

/// Saving a GIF or image from a link he typed or pasted. The only network use besides model
/// downloads, and it runs only when he taps Download: an ephemeral session (no cookies, no cache),
/// https only, size-capped, and the bytes must really be an image before anything is kept.
enum LinkImageDownload {
    enum Failure: LocalizedError {
        case badLink, notImage, tooBig, http(Int)
        var errorDescription: String? {
            switch self {
            case .badLink: "That doesn't look like an https link."
            case .notImage: "That link isn't a GIF or image. Try the direct link to the file."
            case .tooBig: "That file is over 40 MB."
            case .http(let code): "The site answered \(code)."
            }
        }
    }

    static func fetch(_ text: String) async throws -> (data: Data, kind: ImageImport.Kind, url: URL) {
        guard let url = ImageImport.link(text) else { throw Failure.badLink }
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        let (data, final) = try await get(url, accept: "image/gif,image/*;q=0.9", session: session)
        guard let kind = ImageImport.kind(data) else { throw Failure.notImage }
        return (data, kind, final)
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration)
    }

    /// A plain browser-like agent; Reddit refuses requests without one.
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// Size-capped GET, https only (redirects too).
    static func get(_ url: URL, accept: String, session: URLSession, limit: Int = ImageImport.maxBytes,
                    headers: [String: String] = [:], onStatus: ((Int) -> Error?)? = nil) async throws -> (Data, URL) {
        guard url.scheme?.lowercased() == "https" else { throw Failure.badLink }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw onStatus?(http.statusCode) ?? Failure.http(http.statusCode)
        }
        if let final = response.url, final.scheme?.lowercased() != "https" { throw Failure.badLink }
        if response.expectedContentLength > Int64(limit) { throw Failure.tooBig }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit { throw Failure.tooBig }
        }
        return (data, response.url ?? url)
    }

    // MARK: Reddit (build 14)

    /// The media in a Reddit post he linked: the post's public JSON, read on the phone.
    static func redditMedia(_ link: URL) async throws -> [RedditLink.Media] {
        let media = try await redditPost(link).media
        guard !media.isEmpty else { throw RedditLink.Failure.noMedia }
        return media
    }

    /// The media in a Reddit post he linked, and the page it links to off Reddit, if it's a link post
    /// (`RedditLink.externalLink`), where the GIF or video itself may be when Reddit only has a still.
    static func redditPost(_ link: URL) async throws -> (media: [RedditLink.Media], external: URL?) {
        guard var target = RedditLink.target(link) else { throw RedditLink.Failure.notAPost }
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        if case .resolve(let short) = target {
            // v.redd.it and share links redirect to the post page.
            let (_, final) = try await get(short, accept: "text/html", session: session, limit: 4 << 20) { RedditLink.failure(status: $0) }
            guard let resolved = RedditLink.target(final), case .post = resolved else { throw RedditLink.Failure.notAPost }
            target = resolved
        }
        switch target {
        case .file(let url):
            return (RedditLink.fileMedia(url), nil)
        case .post(let json):
            let (data, _) = try await get(json, accept: "application/json", session: session, limit: 8 << 20) { RedditLink.failure(status: $0) }
            let external = RedditLink.externalLink(json: data)
            do {
                return (try RedditLink.media(json: data), external)
            } catch RedditLink.Failure.noMedia where external != nil {
                // A link post with no preview at all: the page it links to may still have it.
                return ([], external)
            }
        case .resolve:
            throw RedditLink.Failure.notAPost
        }
    }

    /// Downloads one item: a GIF or image as it is, a video into a temporary file (deleted by the caller).
    static func download(_ media: RedditLink.Media) async throws -> (data: Data?, videoFile: URL?) {
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        switch media.kind {
        case .video:
            let (data, _) = try await get(media.url, accept: "video/mp4,*/*;q=0.5", session: session)
            let file = FileManager.default.temporaryDirectory.appending(path: "reddit-\(UUID().uuidString).mp4")
            try data.write(to: file, options: [.completeFileProtection])
            return (nil, file)
        case .gif, .image:
            let (data, _) = try await get(media.url, accept: "image/gif,image/*;q=0.9", session: session)
            guard ImageImport.kind(data) != nil else { throw Failure.notImage }
            return (data, nil)
        }
    }
}

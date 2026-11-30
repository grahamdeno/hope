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
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("image/gif,image/*;q=0.9", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw Failure.http(http.statusCode) }
        if response.expectedContentLength > Int64(ImageImport.maxBytes) { throw Failure.tooBig }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > ImageImport.maxBytes { throw Failure.tooBig }
        }
        guard let kind = ImageImport.kind(data) else { throw Failure.notImage }
        return (data, kind, response.url ?? url)
    }
}

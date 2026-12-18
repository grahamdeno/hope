import Foundation
import HopeCore

/// "Read links I send" (Settings > Her > What she notices, and her Info tab; off by default): when he sends her
/// a web page from the + menu (Link) or Share > Hope, this fetches only that one page so she can talk about it.
/// One plain GET, https only, ephemeral session, no cookies, size-capped, and redirects must stay on https.
/// Nothing about him is sent, and nothing from the page is kept except a short opening in her note for a couple
/// of hours (`LinkPage`, which also leaves out anything the adult-only rule flags).
enum LinkReader {
    static let enabledKey = "linkReadingOn"

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    enum Problem: LocalizedError {
        case off, badLink, unreachable, notAPage, nothingToRead
        var errorDescription: String? {
            switch self {
            case .off: "Turn on Read links I send (\(Where.whatSheNotices)) first."
            case .badLink: "That doesn't look like a web link."
            case .unreachable: "That page didn't open."
            case .notAPage: "That link isn't a web page she can read."
            case .nothingToRead: "That page has nothing she can read (it may need a login or run only in a browser)."
            }
        }
    }

    struct Page {
        let url: URL
        let title: String
        let noteLine: String
    }

    static func read(_ url: URL) async throws -> Page {
        guard enabled else { throw Problem.off }
        guard url.scheme == "https", let host = url.host else { throw Problem.badLink }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw Problem.unreachable }
        guard response.url?.scheme == "https" else { throw Problem.unreachable }
        guard data.count <= LinkPage.maxBytes else { throw Problem.notAPage }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard type.isEmpty || type.contains("html") || type.contains("text/plain") else { throw Problem.notAPage }
        let html = String(decoding: data, as: UTF8.self)
        let finalHost = response.url?.host ?? host
        let paragraphs = await Task.detached(priority: .userInitiated) { LinkPage.paragraphs(fromHTML: html) }.value
        let title = LinkPage.title(fromHTML: html, host: finalHost)
        guard let line = LinkPage.noteLine(title: title, host: finalHost, excerpt: LinkPage.excerpt(paragraphs)) else {
            throw Problem.nothingToRead
        }
        return Page(url: response.url ?? url, title: title, noteLine: line)
    }
}

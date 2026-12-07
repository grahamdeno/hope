import Foundation
import SwiftData
import HopeCore

/// Library > Add from link, and Share > Hope > Add to her library (from Safari): fetches a story's pages on the
/// phone and saves them as one plain book on her shelf (`StoryLink` in HopeCore picks out the story text, title,
/// author and the next pages). Only when he taps Add. One plain GET per page, https only, ephemeral session, no
/// cookies, size-capped, a short pause between pages; no web view. From Safari, page 1 is the page Safari already
/// showed him (handed over by the Share extension), so only later pages are fetched. Nothing about him is sent. Like any reader, the text is kept as it is, with no content screening (his rule).
enum StoryLinkFetch {
    enum Problem: LocalizedError {
        case badLink, unreachable, noStory
        var errorDescription: String? {
            switch self {
            case .badLink: "That doesn't look like a web link."
            case .unreachable: "That page didn't open. Check the link, or share it from Safari (Share > Hope)."
            case .noStory: "Hope couldn't find a story on that page. It may need a login. Try sharing it from Safari, or copy the text into Paste a story."
            }
        }
    }

    /// A browser-like agent, so story sites send the normal page. Says nothing about him or the phone's owner.
    static let agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// A page fetch: the HTML, a passing failure worth trying again (lost connection, timeout, busy site, or he
    /// left Hope and iOS stopped it), or a page that isn't there.
    enum Fetched {
        case html(String)
        case transient
        case gone
    }

    /// One page's HTML with a plain GET, tried again after a passing failure (`LinkQueue.attempts`).
    static func fetch(_ url: URL) async -> Fetched {
        guard url.scheme == "https" else { return .gone }
        for attempt in 1...LinkQueue.attempts {
            if Task.isCancelled { return .transient }
            let result = await once(url)
            guard case .transient = result else { return result }
            if attempt < LinkQueue.attempts {
                try? await Task.sleep(for: .seconds(LinkQueue.retryDelay(attempt: attempt)))
            }
        }
        return .transient
    }

    private static func once(_ url: URL) async -> Fetched {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpShouldHandleCookies = false
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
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
        guard response.url?.scheme == "https", data.count <= StoryLink.maxBytesPerPage else { return .gone }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard type.isEmpty || type.contains("html") || type.contains("text/plain") else { return .gone }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else { return .gone }
        return .html(text)
    }

    enum PageResult {
        case page(StoryLink.Page)
        /// Couldn't be fetched just now (try the whole job again later).
        case transient
        /// Fetched, but there's no story text on it, or it isn't there.
        case empty
    }

    /// One page read: the page Safari handed over when there is one, else a plain GET.
    static func page(_ url: URL, given: String? = nil) async -> PageResult {
        if let given, let page = await parse(given, url: url), enough(page) { return .page(page) }
        switch await fetch(url) {
        case .html(let plain):
            if let page = await parse(plain, url: url), enough(page) { return .page(page) }
            return .empty
        case .transient: return .transient
        case .gone: return .empty
        }
    }

    static func enough(_ page: StoryLink.Page) -> Bool {
        StoryLink.wordCount(page.paragraphs) >= StoryLink.minWords
    }

    static func parse(_ html: String, url: URL) async -> StoryLink.Page? {
        await Task.detached(priority: .userInitiated) { StoryLink.page(html: html, url: url) }.value
    }
}

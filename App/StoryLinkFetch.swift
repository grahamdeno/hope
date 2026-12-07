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

    /// One page's HTML with a plain GET.
    static func html(_ url: URL) async -> String? {
        guard url.scheme == "https" else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpShouldHandleCookies = false
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.url?.scheme == "https", data.count <= StoryLink.maxBytesPerPage else { return nil }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard type.isEmpty || type.contains("html") || type.contains("text/plain") else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
    }

    /// One page read: the page Safari handed over when there is one, else a plain GET.
    static func page(_ url: URL, given: String? = nil) async -> StoryLink.Page? {
        if let given, let page = await parse(given, url: url), enough(page) { return page }
        if let plain = await html(url), let page = await parse(plain, url: url), enough(page) { return page }
        return nil
    }

    static func enough(_ page: StoryLink.Page) -> Bool {
        StoryLink.wordCount(page.paragraphs) >= StoryLink.minWords
    }

    static func parse(_ html: String, url: URL) async -> StoryLink.Page? {
        await Task.detached(priority: .userInitiated) { StoryLink.page(html: html, url: url) }.value
    }
}

/// Runs one import and saves the book.
@MainActor
enum StoryLinkImport {
    /// `sharedHTML` is the page Safari handed to Share > Hope (used for page 1 when it is page 1).
    /// `progress` gets short lines such as "Page 2 of 5…".
    static func run(_ link: URL, sharedHTML: String? = nil, context: ModelContext,
                    progress: @escaping (String) -> Void) async -> BookImporter.Outcome {
        guard link.scheme == "https", link.host != nil else { return .failed(StoryLinkFetch.Problem.badLink.localizedDescription) }
        let start = StoryLink.firstPage(link)
        progress("Opening the story…")
        let given = StoryLink.isLaterPage(link) ? nil : sharedHTML
        guard let first = await StoryLinkFetch.page(start, given: given) else {
            return .failed(StoryLinkFetch.Problem.noStory.localizedDescription)
        }
        var pages = [first]
        var walk = StoryLink.Walk(story: start, first: first)
        while let next = walk.nextPage() {
            guard !Task.isCancelled else { return .failed("Stopped.") }
            if let total = walk.knownTotal {
                progress("Page \(walk.pages) of \(total)…")
            } else {
                progress("Page \(walk.pages)…")
            }
            try? await Task.sleep(for: .milliseconds(400))
            guard let page = await StoryLinkFetch.page(next) else { break }
            pages.append(page)
            walk.take(page)
        }
        guard !Task.isCancelled else { return .failed("Stopped.") }
        progress("Saving…")
        let book: LibraryImport.Book
        do {
            book = try await Task.detached(priority: .userInitiated) { try StoryLink.book(pages: pages, url: start) }.value
        } catch {
            return .failed(StoryLinkFetch.Problem.noStory.localizedDescription)
        }
        return BookImporter.save(book, source: "web", context: context)
    }
}

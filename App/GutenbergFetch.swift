import Foundation
import HopeCore

/// Project Gutenberg, only when he searches for a classic in the Literature shelf: Gutendex's search (only the
/// words he types) and then that one book's plain text from gutenberg.org when he taps Add. Ephemeral session,
/// no cookies, size-capped. Nothing about him is sent.
enum GutenbergFetch {
    private static func get(_ url: URL, maxBytes: Int) async -> Data? {
        guard url.scheme == "https" else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= maxBytes else { return nil }
        // Redirects must stay on gutenberg.org or gutendex.com.
        if let host = response.url?.host, !(host.hasSuffix("gutenberg.org") || host.hasSuffix("gutendex.com")) { return nil }
        return data
    }

    static func search(_ text: String) async -> [LibraryImport.GutendexPage.Work] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var parts = URLComponents(string: "https://gutendex.com/books")
        parts?.queryItems = [URLQueryItem(name: "search", value: String(query.prefix(120)))]
        guard let url = parts?.url, let data = await get(url, maxBytes: 2_000_000),
              let page = try? JSONDecoder().decode(LibraryImport.GutendexPage.self, from: data) else { return [] }
        return (page.results ?? []).filter { $0.textURL != nil }
    }

    static func text(of work: LibraryImport.GutendexPage.Work) async -> String? {
        guard let url = work.textURL, let data = await get(url, maxBytes: LibraryImport.maxFileBytes) else { return nil }
        return (try? LibraryImport.text(fromTXT: data)).map(LibraryImport.stripGutenberg)
    }
}

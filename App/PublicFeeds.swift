import SwiftUI
import HopeCore

/// Small public, keyless feeds for What she notices, each only while its switch is on (all off by default):
/// - Public holidays (Nager.Date, US), fetched once a year.
/// - On this day (Wikipedia's featured events), fetched once a day.
/// - Air quality (Open-Meteo, US AQI) for a rough location (already rounded to about 11 km by
///   `WorldContext.coarse` in WorldContextCenter), at most once an hour.
/// - Book search (Open Library), only the words he types when he looks up what he's reading, and its covers.
/// Plain HTTPS GETs through an ephemeral session (no cookies), size-capped. Nothing about him is sent
/// beyond what each request names, and every failure is silent.
@MainActor
enum PublicFeeds {
    private static let maxBytes = 2_000_000

    private static func get<T: Decodable>(_ url: URL, as type: T.Type) async -> T? {
        guard url.scheme == "https" else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        // Wikimedia asks every client to name itself; this names only the app.
        request.setValue("Hope/1.0 (personal iPhone app)", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= maxBytes else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func holidays(year: Int) async -> [DailyContext.Holiday]? {
        guard let url = URL(string: "https://date.nager.at/api/v3/PublicHolidays/\(year)/US") else { return nil }
        return await get(url, as: [DailyContext.Holiday].self)
    }

    static func onThisDay(month: Int, day: Int) async -> DailyContext.OnThisDay? {
        guard let url = URL(string: String(format: "https://en.wikipedia.org/api/rest_v1/feed/onthisday/selected/%02d/%02d", month, day)) else { return nil }
        return await get(url, as: DailyContext.OnThisDay.self)
    }

    private struct AirAnswer: Decodable {
        struct Current: Decodable { var us_aqi: Double? }
        var current: Current?
    }

    /// `latitude` and `longitude` must already be rounded (`WorldContext.coarse`).
    static func airQuality(latitude: Double, longitude: Double) async -> Int? {
        var parts = URLComponents(string: "https://air-quality-api.open-meteo.com/v1/air-quality")
        parts?.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.1f", latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.1f", longitude)),
            URLQueryItem(name: "current", value: "us_aqi"),
        ]
        guard let url = parts?.url, let answer = await get(url, as: AirAnswer.self), let aqi = answer.current?.us_aqi else { return nil }
        return Int(aqi.rounded())
    }

    static func searchBooks(_ text: String) async -> [DailyContext.Book] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var parts = URLComponents(string: "https://openlibrary.org/search.json")
        parts?.queryItems = [
            URLQueryItem(name: "q", value: String(query.prefix(120))),
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "fields", value: "key,title,author_name,first_publish_year,cover_i"),
        ]
        guard let url = parts?.url else { return [] }
        return await get(url, as: DailyContext.BookSearch.self)?.books ?? []
    }

    static func coverURL(_ book: DailyContext.Book) -> URL? {
        book.coverID.flatMap { URL(string: "https://covers.openlibrary.org/b/id/\($0)-M.jpg") }
    }
}

/// Settings > What she notices > What he's reading: look a book up on Open Library and pick it.
struct BookPickerView: View {
    @State private var center = WorldContextCenter.shared
    @State private var query = ""
    @State private var results: [DailyContext.Book] = []
    @State private var searching = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if let book = center.book {
                Section("Reading now") {
                    BookRow(book: book)
                    Button("Finished or stopped", role: .destructive) { center.book = nil }
                }
            }
            Section {
                ForEach(results) { book in
                    Button {
                        center.book = book
                        dismiss()
                    } label: { BookRow(book: book) }
                    .buttonStyle(.plain)
                }
                if searching { ProgressView() }
            } footer: {
                Text("Searches Open Library with only the words you type. She knows the title and author, nothing else.")
            }
        }
        .searchable(text: $query, prompt: "Title or author")
        .onSubmit(of: .search) {
            searching = true
            Task {
                results = await PublicFeeds.searchBooks(query)
                searching = false
            }
        }
        .navigationTitle("What he's reading")
    }
}

private struct BookRow: View {
    let book: DailyContext.Book

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: PublicFeeds.coverURL(book)) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "book.closed").foregroundStyle(.secondary)
            }
            .frame(width: 36, height: 54)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title).font(.subheadline)
                Text([book.author, book.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

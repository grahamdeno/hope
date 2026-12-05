import Foundation
import HopeCore

/// The Washington Capitals' schedule and scores, only while "Capitals games" is on (What she notices, off by
/// default). One plain HTTPS GET to the NHL's public web API: no key, no account, no cookies (ephemeral
/// session), nothing about him in the request. Size-capped, cached, fetched a few times a day (every 15
/// minutes around game time), and any failure is silent.
@MainActor
@Observable
final class HockeyFeed {
    static let shared = HockeyFeed()

    static let onKey = "world.capitals"
    private static let cacheKey = "world.capitalsSchedule"
    private static let fetchedKey = "world.capitalsFetchedAt"
    private static let endpoint = URL(string: "https://api-web.nhle.com/v1/club-schedule-season/\(HockeyContext.team)/now")!
    private static let site = "https://www.nhl.com"
    private static let maxBytes = 3_000_000

    private(set) var schedule: HockeyContext.Schedule?
    private(set) var fetchedAt: Date?
    @ObservationIgnored private var fetching = false

    var isOn: Bool {
        get { access(keyPath: \.isOn); return UserDefaults.standard.bool(forKey: Self.onKey) }
        set {
            withMutation(keyPath: \.isOn) { UserDefaults.standard.set(newValue, forKey: Self.onKey) }
            if !newValue { forget() }
        }
    }

    init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.cacheKey) {
            schedule = try? JSONDecoder().decode(HockeyContext.Schedule.self, from: data)
        }
        fetchedAt = defaults.object(forKey: Self.fetchedKey) as? Date
    }

    func noteLine(now: Date) -> String? {
        guard isOn else { return nil }
        return HockeyContext.noteLine(schedule, fetchedAt: fetchedAt, now: now)
    }

    /// The highlights (or game page) on nhl.com for a finished game; opened in Safari when he taps it.
    func highlightsURL(_ game: HockeyContext.Game) -> URL? {
        game.highlightsPath.flatMap { URL(string: Self.site + $0) }
    }

    func refreshIfStale(force: Bool = false) async {
        guard isOn, !fetching else { return }
        let now = Date()
        if !force, let fetchedAt, now.timeIntervalSince(fetchedAt) < HockeyContext.refreshInterval(schedule, now: now) { return }
        fetching = true
        defer { fetching = false }
        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= Self.maxBytes,
              let decoded = try? JSONDecoder().decode(HockeyContext.Schedule.self, from: data) else { return }
        schedule = decoded
        fetchedAt = now
        UserDefaults.standard.set(data, forKey: Self.cacheKey)
        UserDefaults.standard.set(now, forKey: Self.fetchedKey)
    }

    private func forget() {
        schedule = nil
        fetchedAt = nil
        UserDefaults.standard.removeObject(forKey: Self.cacheKey)
        UserDefaults.standard.removeObject(forKey: Self.fetchedKey)
    }
}

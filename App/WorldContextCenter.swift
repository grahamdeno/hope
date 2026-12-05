import Foundation
import UIKit
import EventKit
import CoreLocation
import WeatherKit
import HopeCore

/// Gathers the real-world context for her turn note, each part behind its own switch in
/// Settings > Her > What she notices:
/// - Calendar (EventKit, read on the phone, needs his permission; off until he turns it on).
/// - Battery (UIDevice, no permission; on by default).
/// - Weather (Apple WeatherKit, off by default). The ONE network exception for context: only a rough
///   location (rounded to about 11 km) goes to Apple's weather service. Never chat text, photos or anything
///   else. The location is not stored.
///
/// `noteLines` is synchronous and only reads what's already on the phone; weather is refreshed in the
/// background (`refreshIfStale`) and read from the last answer.
@MainActor
@Observable
final class WorldContextCenter: NSObject {
    static let shared = WorldContextCenter()

    enum Key {
        static let calendar = "world.calendar"
        static let battery = "world.battery"
        static let weather = "world.weather"
        static let lastWeather = "world.lastWeather"
    }

    private let defaults = UserDefaults.standard
    private let eventStore = EKEventStore()
    private let locationManager = CLLocationManager()
    private var locationWaiters: [CheckedContinuation<CLLocation?, Never>] = []
    private var refreshing = false
    /// Refetch weather after this long.
    private static let weatherRefresh: TimeInterval = 45 * 60

    private(set) var lastWeather: WorldContext.Weather?
    private(set) var weatherError: String?
    private(set) var attributionMark: URL?
    private(set) var attributionLegal: URL?

    var calendarOn: Bool {
        get { access(keyPath: \.calendarOn); return defaults.bool(forKey: Key.calendar) }
        set { withMutation(keyPath: \.calendarOn) { defaults.set(newValue, forKey: Key.calendar) } }
    }
    var batteryOn: Bool {
        get { access(keyPath: \.batteryOn); return defaults.object(forKey: Key.battery) as? Bool ?? true }
        set { withMutation(keyPath: \.batteryOn) { defaults.set(newValue, forKey: Key.battery) } }
    }
    var weatherOn: Bool {
        get { access(keyPath: \.weatherOn); return defaults.bool(forKey: Key.weather) }
        set { withMutation(keyPath: \.weatherOn) { defaults.set(newValue, forKey: Key.weather) } }
    }

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyReduced
        if let data = defaults.data(forKey: Key.lastWeather) {
            lastWeather = try? JSONDecoder().decode(WorldContext.Weather.self, from: data)
        }
    }

    // MARK: The note

    /// The context lines for his newest message. Reads only what's on the phone; never waits on the network.
    func noteLines(now: Date, intimate: Bool) -> [String] {
        let calendar = calendarOn ? WorldContext.calendarLine(upcomingEvents(now: now), now: now, intimate: intimate) : nil
        let battery = batteryOn ? batteryLine() : nil
        let weather = weatherOn ? WorldContext.weatherLine(lastWeather, now: now, fahrenheit: Self.usesFahrenheit) : nil
        return WorldContext.noteLines(calendar: calendar, battery: battery, weather: weather)
    }

    static var usesFahrenheit: Bool {
        Locale.current.measurementSystem == .us
    }

    // MARK: Calendar

    var calendarAuthorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    /// Asks for calendar access (once; iOS shows its own prompt). Returns whether it's allowed.
    func requestCalendar() async -> Bool {
        if calendarAuthorized { return true }
        let granted = (try? await eventStore.requestFullAccessToEvents()) ?? false
        if !granted { calendarOn = false }
        return granted
    }

    private func upcomingEvents(now: Date) -> [WorldContext.Event] {
        guard calendarAuthorized else { return [] }
        let predicate = eventStore.predicateForEvents(withStart: now.addingTimeInterval(-12 * 3600),
                                                      end: now.addingTimeInterval(WorldContext.lookAhead),
                                                      calendars: nil)
        return eventStore.events(matching: predicate)
            .filter { $0.status != .canceled }
            .map { WorldContext.Event(title: $0.title ?? "", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay) }
    }

    // MARK: Battery

    private func batteryLine() -> String? {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        let level = device.batteryLevel < 0 ? nil : Double(device.batteryLevel)
        let state: WorldContext.Charging
        switch device.batteryState {
        case .charging: state = .charging
        case .full: state = .full
        case .unplugged: state = .unplugged
        default: state = .unknown
        }
        return WorldContext.batteryLine(level: level, state: state)
    }

    // MARK: Weather (WeatherKit, opt-in)

    var locationAuthorized: Bool {
        let status = locationManager.authorizationStatus
        return status == .authorizedWhenInUse || status == .authorizedAlways
    }

    /// Turning weather on asks for (approximate) location and fetches once.
    func enableWeather() async {
        weatherOn = true
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        await refreshIfStale(force: true)
    }

    /// Fetches weather when it's on and the last answer is old. Cheap to call often.
    func refreshIfStale(force: Bool = false) async {
        guard weatherOn, !refreshing else { return }
        if !force, let lastWeather, Date().timeIntervalSince(lastWeather.fetchedAt) < Self.weatherRefresh { return }
        refreshing = true
        defer { refreshing = false }
        guard let location = await currentLocation() else {
            weatherError = locationAuthorized ? "Couldn't find your rough location." : "Location is off for Hope. Allow it in Settings > Hope > Location (Approximate is enough)."
            return
        }
        // Only a rough area leaves the phone.
        let rough = CLLocation(latitude: WorldContext.coarse(location.coordinate.latitude),
                               longitude: WorldContext.coarse(location.coordinate.longitude))
        do {
            let (current, daily) = try await WeatherService.shared.weather(for: rough, including: .current, .daily)
            let today = daily.forecast.first
            let weather = WorldContext.Weather(
                condition: current.condition.description,
                temperatureC: current.temperature.converted(to: .celsius).value,
                highC: today?.highTemperature.converted(to: .celsius).value,
                lowC: today?.lowTemperature.converted(to: .celsius).value,
                precipitationChance: today?.precipitationChance,
                fetchedAt: Date())
            lastWeather = weather
            weatherError = nil
            if let data = try? JSONEncoder().encode(weather) { defaults.set(data, forKey: Key.lastWeather) }
            if attributionLegal == nil, let attribution = try? await WeatherService.shared.attribution {
                attributionMark = attribution.combinedMarkLightURL
                attributionLegal = attribution.legalPageURL
            }
        } catch {
            weatherError = "Weather isn't available yet (\(error.localizedDescription)). WeatherKit may still need turning on for Hope's app ID."
        }
    }

    /// Turning weather off forgets the last answer too.
    func disableWeather() {
        weatherOn = false
        lastWeather = nil
        weatherError = nil
        defaults.removeObject(forKey: Key.lastWeather)
    }

    private func currentLocation() async -> CLLocation? {
        guard locationAuthorized else { return nil }
        return await withCheckedContinuation { continuation in
            locationWaiters.append(continuation)
            if locationWaiters.count == 1 { locationManager.requestLocation() }
        }
    }

    fileprivate func finishLocation(_ location: CLLocation?) {
        let waiters = locationWaiters
        locationWaiters = []
        waiters.forEach { $0.resume(returning: location) }
    }
}

extension WorldContextCenter: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let last = locations.last
        Task { @MainActor in self.finishLocation(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finishLocation(nil) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if self.weatherOn, self.locationAuthorized { await self.refreshIfStale(force: self.lastWeather == nil) }
        }
    }
}

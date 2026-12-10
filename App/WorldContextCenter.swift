import Foundation
import UIKit
import EventKit
import CoreLocation
import WeatherKit
import HealthKit
import MediaPlayer
import HopeCore

/// Gathers the real-world context for her turn note, each part behind its own switch in
/// Settings > Her > What she notices:
/// - Focus (Hope's Focus filter, set up by him in iOS Settings > Focus; no permission).
/// - Where he is: home, work, out or traveling, against places he saved on this phone. Only the kind of
///   place reaches her; the saved spots stay on the phone (rounded to about 100 m) and are never sent.
/// - Calendar and Reminders (EventKit, read on the phone, each needs his permission).
/// - Health (HealthKit, read only: last night's sleep, today's steps and workouts).
/// - Now playing (the Music app's current song; needs Apple Music library permission).
/// - Battery (UIDevice, no permission; on by default).
/// - Weather (Apple WeatherKit, off by default). The ONE network exception for context: only a rough
///   location (rounded to about 11 km) goes to Apple's weather service. Never chat text, photos or anything
///   else. That location is not stored.
///
/// `noteLines` is synchronous and only reads what's already on the phone; the slower sources are refreshed
/// in the background while Hope is open (`refreshIfStale`) and read from the last answer.
@MainActor
@Observable
final class WorldContextCenter: NSObject {
    static let shared = WorldContextCenter()

    enum Key {
        static let calendar = "world.calendar"
        static let battery = "world.battery"
        static let weather = "world.weather"
        static let lastWeather = "world.lastWeather"
        static let focus = "world.focus"
        static let focusKind = "world.focusKind"
        static let place = "world.place"
        static let home = "world.homeSpot"
        static let work = "world.workSpot"
        static let health = "world.health"
        static let music = "world.music"
        static let reminders = "world.reminders"
        static let actions = "world.actions"
        static let sun = "world.sun"
        static let holidays = "world.holidays"
        static let holidayCache = "world.holidayCache"
        static let onThisDay = "world.onThisDay"
        static let onThisDayCache = "world.onThisDayCache"
        static let air = "world.air"
        static let book = "world.book"
    }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let eventStore = EKEventStore()
    @ObservationIgnored private let healthStore = HKHealthStore()
    @ObservationIgnored private let locationManager = CLLocationManager()
    @ObservationIgnored private var locationWaiters: [CheckedContinuation<CLLocation?, Never>] = []
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var lastLocalRefresh: Date?
    /// Refetch weather after this long.
    private static let weatherRefresh: TimeInterval = 45 * 60
    /// Re-read health, reminders and place after this long.
    private static let localRefresh: TimeInterval = 15 * 60

    private(set) var lastWeather: WorldContext.Weather?
    private(set) var weatherError: String?
    private(set) var attributionLegal: URL?
    private(set) var place: WorldContext.Place?
    private(set) var placeError: String?
    private(set) var healthLineCache: String?
    private(set) var reminderTitles: [String] = []
    private(set) var sunTimes: (rise: Date, set: Date)?
    private(set) var holidayList: [DailyContext.Holiday] = []
    @ObservationIgnored private var holidayYears: Set<Int> = []
    private(set) var todayEvent: DailyContext.OnThisDay.Event?
    @ObservationIgnored private var todayEventDay: String?
    private(set) var airQuality: Int?
    /// A book from the Literature shelf he asked to talk about, for two hours.
    @ObservationIgnored private var readingAlong: (line: String, until: Date)?
    /// A page or book he just sent her (+ menu: Link, Send her a book), for a couple of hours.
    @ObservationIgnored private var sentToHer: (line: String, until: Date)?
    @ObservationIgnored private var airFetchedAt: Date?

    private func flag(_ key: String, default value: Bool = false) -> Bool {
        defaults.object(forKey: key) as? Bool ?? value
    }

    var calendarOn: Bool {
        get { access(keyPath: \.calendarOn); return flag(Key.calendar) }
        set { withMutation(keyPath: \.calendarOn) { defaults.set(newValue, forKey: Key.calendar) } }
    }
    var batteryOn: Bool {
        get { access(keyPath: \.batteryOn); return flag(Key.battery, default: true) }
        set { withMutation(keyPath: \.batteryOn) { defaults.set(newValue, forKey: Key.battery) } }
    }
    var weatherOn: Bool {
        get { access(keyPath: \.weatherOn); return flag(Key.weather) }
        set { withMutation(keyPath: \.weatherOn) { defaults.set(newValue, forKey: Key.weather) } }
    }
    var focusOn: Bool {
        get { access(keyPath: \.focusOn); return flag(Key.focus, default: true) }
        set { withMutation(keyPath: \.focusOn) { defaults.set(newValue, forKey: Key.focus) } }
    }
    var placeOn: Bool {
        get { access(keyPath: \.placeOn); return flag(Key.place) }
        set { withMutation(keyPath: \.placeOn) { defaults.set(newValue, forKey: Key.place); if !newValue { place = nil } } }
    }
    var healthOn: Bool {
        get { access(keyPath: \.healthOn); return flag(Key.health) }
        set { withMutation(keyPath: \.healthOn) { defaults.set(newValue, forKey: Key.health); if !newValue { healthLineCache = nil } } }
    }
    var musicOn: Bool {
        get { access(keyPath: \.musicOn); return flag(Key.music) }
        set { withMutation(keyPath: \.musicOn) { defaults.set(newValue, forKey: Key.music) } }
    }
    var remindersOn: Bool {
        get { access(keyPath: \.remindersOn); return flag(Key.reminders) }
        set { withMutation(keyPath: \.remindersOn) { defaults.set(newValue, forKey: Key.reminders); if !newValue { reminderTitles = [] } } }
    }

    /// Lets her offer reminders and calendar events, which he confirms with a tap before anything is saved.
    var actionsOn: Bool {
        get { access(keyPath: \.actionsOn); return flag(Key.actions) }
        set { withMutation(keyPath: \.actionsOn) { defaults.set(newValue, forKey: Key.actions) } }
    }

    var sunOn: Bool {
        get { access(keyPath: \.sunOn); return flag(Key.sun) }
        set { withMutation(keyPath: \.sunOn) { defaults.set(newValue, forKey: Key.sun); if !newValue { sunTimes = nil } } }
    }
    var holidaysOn: Bool {
        get { access(keyPath: \.holidaysOn); return flag(Key.holidays) }
        set { withMutation(keyPath: \.holidaysOn) { defaults.set(newValue, forKey: Key.holidays) } }
    }
    var onThisDayOn: Bool {
        get { access(keyPath: \.onThisDayOn); return flag(Key.onThisDay) }
        set { withMutation(keyPath: \.onThisDayOn) { defaults.set(newValue, forKey: Key.onThisDay) } }
    }
    var airOn: Bool {
        get { access(keyPath: \.airOn); return flag(Key.air) }
        set { withMutation(keyPath: \.airOn) { defaults.set(newValue, forKey: Key.air); if !newValue { airQuality = nil; airFetchedAt = nil } } }
    }
    /// The book he picked in What he's reading (Open Library); nil when none.
    var book: DailyContext.Book? {
        get { access(keyPath: \.book); return defaults.data(forKey: Key.book).flatMap { try? JSONDecoder().decode(DailyContext.Book.self, from: $0) } }
        set { withMutation(keyPath: \.book) { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.book) } }
    }

    /// The Focus the system told Hope about (through the Focus filter); nil when none is on.
    var focus: WorldContext.FocusKind? {
        get { access(keyPath: \.focus); return defaults.string(forKey: Key.focusKind).flatMap(WorldContext.FocusKind.init(rawValue:)) }
        set { withMutation(keyPath: \.focus) { defaults.set(newValue?.rawValue, forKey: Key.focusKind) } }
    }

    /// Her own messages wait while a Work, Sleep or Driving focus is on.
    var holdsInitiative: Bool { focusOn && WorldContext.holdsInitiative(focus) }

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        if let data = defaults.data(forKey: Key.lastWeather) {
            lastWeather = try? JSONDecoder().decode(WorldContext.Weather.self, from: data)
        }
        if let data = defaults.data(forKey: Key.holidayCache),
           let cached = try? JSONDecoder().decode([DailyContext.Holiday].self, from: data) {
            holidayList = cached
            holidayYears = Set(cached.compactMap { Int($0.date.prefix(4)) })
        }
    }

    // MARK: The note

    /// The context lines for his newest message, in priority order. Reads only what's on the phone; never
    /// waits on the network.
    func noteLines(now: Date, intimate: Bool) -> [String] {
        WorldContext.noteLines([
            focusOn ? WorldContext.focusLine(focus) : nil,
            placeOn ? WorldContext.placeLine(place) : nil,
            weatherOn ? WorldContext.weatherLine(lastWeather, now: now, fahrenheit: Self.usesFahrenheit) : nil,
            HockeyFeed.shared.noteLine(now: now),
            holidaysOn ? DailyContext.holidayLine(holidayList, now: now) : nil,
            airOn ? DailyContext.airQualityLine(usAQI: airQuality) : nil,
            sunOn ? DailyContext.sunLine(rise: sunTimes?.rise, set: sunTimes?.set, now: now) : nil,
            sunOn ? DailyContext.moonLine(now) : nil,
            calendarOn ? WorldContext.calendarLine(upcomingEvents(now: now), now: now, intimate: intimate) : nil,
            remindersOn ? WorldContext.remindersLine(reminderTitles, intimate: intimate) : nil,
            healthOn ? healthLineCache : nil,
            musicOn ? nowPlayingLine() : nil,
            DailyContext.readingLine(book),
            readingAlong.flatMap { $0.until > now ? $0.line : nil },
            sentToHer.flatMap { $0.until > now ? $0.line : nil },
            onThisDayOn ? DailyContext.onThisDayLine(todayEvent) : nil,
            batteryOn ? batteryLine() : nil,
        ])
    }

    static var usesFahrenheit: Bool {
        Locale.current.measurementSystem == .us
    }

    /// Re-reads the slower sources when they're old. Cheap to call often.
    func refreshIfStale(force: Bool = false) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if force || lastLocalRefresh.map({ Date().timeIntervalSince($0) >= Self.localRefresh }) ?? true {
            lastLocalRefresh = Date()
            if healthOn { await refreshHealth() }
            if remindersOn { await refreshReminders() }
            if placeOn { await refreshPlace() }
            if sunOn || airOn { await refreshSunAndAir() }
        }
        if holidaysOn { await refreshHolidays() }
        if onThisDayOn { await refreshOnThisDay() }
        await HockeyFeed.shared.refreshIfStale(force: force)
        if weatherOn, force || lastWeather.map({ Date().timeIntervalSince($0.fetchedAt) >= Self.weatherRefresh }) ?? true {
            await refreshWeather()
        }
    }

    // MARK: Calendar and Reminders

    var calendarAuthorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    var remindersAuthorized: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }

    /// Asks for calendar access (once; iOS shows its own prompt). Returns whether it's allowed.
    func requestCalendar() async -> Bool {
        if calendarAuthorized { return true }
        let granted = (try? await eventStore.requestFullAccessToEvents()) ?? false
        if !granted { calendarOn = false }
        return granted
    }

    func requestReminders() async -> Bool {
        if !remindersAuthorized {
            let granted = (try? await eventStore.requestFullAccessToReminders()) ?? false
            if !granted { remindersOn = false; return false }
        }
        await refreshReminders()
        return true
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

    private func refreshReminders() async {
        guard remindersAuthorized else { reminderTitles = []; return }
        let endOfToday = Calendar.current.startOfDay(for: Date()).addingTimeInterval(24 * 3600)
        let predicate = eventStore.predicateForIncompleteReminders(withDueDateStarting: nil, ending: endOfToday, calendars: nil)
        let titles: [String] = await withCheckedContinuation { continuation in
            eventStore.fetchReminders(matching: predicate) { reminders in
                let sorted = (reminders ?? []).sorted {
                    ($0.dueDateComponents?.date ?? .distantFuture) < ($1.dueDateComponents?.date ?? .distantFuture)
                }
                continuation.resume(returning: sorted.compactMap { $0.title })
            }
        }
        reminderTitles = titles
    }

    // MARK: Reminders and events she offers (saved only after he taps Add)

    var eventsWritable: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        return status == .fullAccess || status == .writeOnly
    }

    /// On, and allowed to save at least one of the two.
    var actionsReady: Bool { actionsOn && (remindersAuthorized || eventsWritable) }

    /// Asks to add reminders (full access; Reminders has no add-only level) and calendar events (add-only
    /// unless calendar reading is already allowed).
    func requestActions() async {
        actionsOn = true
        if !remindersAuthorized { _ = try? await eventStore.requestFullAccessToReminders() }
        if !eventsWritable { _ = try? await eventStore.requestWriteOnlyAccessToEvents() }
        if !remindersAuthorized && !eventsWritable { actionsOn = false }
    }

    struct ActionError: LocalizedError {
        let errorDescription: String?
    }

    /// Saves one action he confirmed. Throws a short reason he can act on.
    func save(_ action: PhoneAction) throws {
        switch action.kind {
        case .reminder:
            guard remindersAuthorized else { throw ActionError(errorDescription: "Allow Reminders for Hope in Settings > Hope.") }
            guard let list = eventStore.defaultCalendarForNewReminders() else { throw ActionError(errorDescription: "No Reminders list to add to.") }
            let reminder = EKReminder(eventStore: eventStore)
            reminder.title = action.title
            reminder.calendar = list
            if let date = action.date {
                let parts: Set<Calendar.Component> = action.allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
                reminder.dueDateComponents = Calendar.current.dateComponents(parts, from: date)
                if !action.allDay { reminder.addAlarm(EKAlarm(absoluteDate: date)) }
            }
            try eventStore.save(reminder, commit: true)
        case .event:
            guard eventsWritable else { throw ActionError(errorDescription: "Allow Calendars for Hope in Settings > Hope.") }
            guard let date = action.date, let calendar = eventStore.defaultCalendarForNewEvents else {
                throw ActionError(errorDescription: "No calendar to add to.")
            }
            let event = EKEvent(eventStore: eventStore)
            event.title = action.title
            event.calendar = calendar
            event.isAllDay = action.allDay
            event.startDate = date
            event.endDate = action.allDay ? date.addingTimeInterval(24 * 3600) : date.addingTimeInterval(TimeInterval(action.minutes * 60))
            try eventStore.save(event, span: .thisEvent, commit: true)
        }
        if action.kind == .reminder, remindersOn { Task { await refreshReminders() } }
    }

    // MARK: Health (read only)

    var healthAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var healthReadTypes: Set<HKObjectType> {
        [HKCategoryType(.sleepAnalysis), HKQuantityType(.stepCount), HKObjectType.workoutType()]
    }

    /// Asks to read sleep, steps and workouts (iOS shows its own sheet). Hope never writes to Health.
    func requestHealth() async {
        guard healthAvailable else { healthOn = false; return }
        do {
            try await healthStore.requestAuthorization(toShare: [], read: healthReadTypes)
            await refreshHealth()
        } catch {
            healthOn = false
        }
    }

    private func refreshHealth() async {
        guard healthAvailable else { return }
        let now = Date()
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: now)
        // Last night: from 6 PM yesterday until now.
        let nightStart = calendar.date(byAdding: .hour, value: -6, to: startOfDay) ?? startOfDay
        var sleep: TimeInterval?
        let sleepDescriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis),
                                         predicate: HKQuery.predicateForSamples(withStart: nightStart, end: now))],
            sortDescriptors: [])
        if let samples = try? await sleepDescriptor.result(for: healthStore) {
            let asleep = HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue)
            let intervals = samples.filter { asleep.contains($0.value) }.map { DateInterval(start: $0.startDate, end: $0.endDate) }
            if !intervals.isEmpty { sleep = WorldContext.mergedDuration(intervals) }
        }
        let today = HKQuery.predicateForSamples(withStart: startOfDay, end: now)
        var steps: Int?
        let stepsDescriptor = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(.stepCount), predicate: today), options: .cumulativeSum)
        if let stats = try? await stepsDescriptor.result(for: healthStore), let sum = stats.sumQuantity() {
            steps = Int(sum.doubleValue(for: .count()))
        }
        var workouts: [WorldContext.Workout] = []
        let workoutDescriptor = HKSampleQueryDescriptor(predicates: [.workout(today)],
                                                        sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)])
        if let found = try? await workoutDescriptor.result(for: healthStore) {
            workouts = found.map { WorldContext.Workout(name: Self.name(of: $0.workoutActivityType), minutes: Int(($0.duration / 60).rounded())) }
        }
        healthLineCache = WorldContext.healthLine(sleep: sleep, steps: steps, workouts: workouts)
    }

    private static func name(of type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: "run"
        case .walking: "walk"
        case .hiking: "hike"
        case .cycling: "bike ride"
        case .swimming: "swim"
        case .yoga: "yoga session"
        case .traditionalStrengthTraining, .functionalStrengthTraining: "strength workout"
        case .highIntensityIntervalTraining: "HIIT workout"
        case .rowing: "row"
        case .elliptical: "elliptical session"
        case .golf: "round of golf"
        default: "workout"
        }
    }

    // MARK: Now playing

    var musicAuthorized: Bool { MPMediaLibrary.authorizationStatus() == .authorized }

    func requestMusic() async {
        if musicAuthorized { return }
        let status = await withCheckedContinuation { continuation in
            MPMediaLibrary.requestAuthorization { continuation.resume(returning: $0) }
        }
        if status != .authorized { musicOn = false }
    }

    private func nowPlayingLine() -> String? {
        guard musicAuthorized else { return nil }
        let player = MPMusicPlayerController.systemMusicPlayer
        guard player.playbackState == .playing, let item = player.nowPlayingItem else { return nil }
        return WorldContext.nowPlayingLine(title: item.title, artist: item.artist)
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

    // MARK: Location (shared by place and weather)

    var locationAuthorized: Bool {
        let status = locationManager.authorizationStatus
        return status == .authorizedWhenInUse || status == .authorizedAlways
    }

    var preciseLocation: Bool { locationManager.accuracyAuthorization == .fullAccuracy }

    private func askLocationIfNeeded() {
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
    }

    private func currentLocation() async -> CLLocation? {
        guard locationAuthorized else { return nil }
        // In the background (her overnight good-morning message) "while using" location can't be asked
        // for: the phone's last known fix from the past day stands in. It's rounded like any other.
        if UIApplication.shared.applicationState == .background {
            guard let last = locationManager.location, Date().timeIntervalSince(last.timestamp) < 24 * 3600 else { return nil }
            return last
        }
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

    // MARK: Place (home, work, out, traveling; never sent)

    struct Spot: Codable { var latitude: Double; var longitude: Double }

    /// Bumped when a spot is saved or forgotten, so Settings redraws.
    private(set) var spotsVersion = 0

    func hasSpot(_ kind: WorldContext.Place) -> Bool { _ = spotsVersion; return spot(kind) != nil }

    private func spot(_ kind: WorldContext.Place) -> CLLocation? {
        guard let data = defaults.data(forKey: kind == .home ? Key.home : Key.work),
              let spot = try? JSONDecoder().decode(Spot.self, from: data) else { return nil }
        return CLLocation(latitude: spot.latitude, longitude: spot.longitude)
    }

    /// For discreet mode's "away from home": whether he's away from his saved home spot right now. Nil
    /// when Hope can't tell (no home spot, or location not allowed). Never asks for location; never sent.
    func isAwayFromHome() async -> Bool? {
        guard let home = spot(.home), locationAuthorized, let here = await currentLocation() else { return nil }
        return DiscreetAuto.isAway(distanceFromHome: here.distance(from: home))
    }

    func enablePlace() async {
        placeOn = true
        askLocationIfNeeded()
        await refreshPlace()
    }

    /// Saves where he is now as home or work, on this phone only, rounded to about 100 m.
    func saveSpot(_ kind: WorldContext.Place) async {
        askLocationIfNeeded()
        guard let here = await currentLocation() else {
            placeError = "Hope needs location to save this place. Allow it in Settings > Hope > Location."
            return
        }
        let round = { (d: Double) in (d * 1000).rounded() / 1000 }
        let spot = Spot(latitude: round(here.coordinate.latitude), longitude: round(here.coordinate.longitude))
        defaults.set(try? JSONEncoder().encode(spot), forKey: kind == .home ? Key.home : Key.work)
        spotsVersion += 1
        placeError = nil
        await refreshPlace()
    }

    func forgetSpot(_ kind: WorldContext.Place) {
        defaults.removeObject(forKey: kind == .home ? Key.home : Key.work)
        spotsVersion += 1
        Task { await refreshPlace() }
    }

    private func refreshPlace() async {
        guard placeOn else { return }
        let home = spot(.home), work = spot(.work)
        guard home != nil || work != nil else { place = nil; return }
        guard let here = await currentLocation() else {
            placeError = locationAuthorized ? nil : "Location is off for Hope. Allow it in Settings > Hope > Location."
            place = nil
            return
        }
        placeError = preciseLocation ? nil : "Precise Location is off for Hope, so home and work may be hard to tell apart."
        place = WorldContext.place(distanceToHome: home.map { here.distance(from: $0) },
                                   distanceToWork: work.map { here.distance(from: $0) })
    }

    // MARK: Reading along (Literature shelf)

    func startReadingAlong(title: String, author: String, passage: String) {
        guard let line = LibraryImport.alongLine(title: title, author: author, passage: passage) else { return }
        readingAlong = (line, Date().addingTimeInterval(2 * 3600))
    }

    /// Keeps a page or book he sent her in her note for `hours` (replaces the last one).
    func rememberSent(_ line: String, hours: Double) {
        sentToHer = (line, Date().addingTimeInterval(hours * 3600))
    }

    // MARK: Sun, moon, holidays, on this day, air quality

    /// Sunrise and sunset are worked out on the phone; air quality asks Open-Meteo for a rough area only.
    private func refreshSunAndAir() async {
        askLocationIfNeeded()
        guard let here = await currentLocation() else { return }
        let now = Date()
        if sunOn {
            sunTimes = DailyContext.sunTimes(on: now, latitude: here.coordinate.latitude, longitude: here.coordinate.longitude)
        }
        if airOn, airFetchedAt.map({ now.timeIntervalSince($0) >= 3600 }) ?? true {
            let lat = WorldContext.coarse(here.coordinate.latitude), lon = WorldContext.coarse(here.coordinate.longitude)
            if let aqi = await PublicFeeds.airQuality(latitude: lat, longitude: lon) {
                airQuality = aqi
                airFetchedAt = now
            }
        }
    }

    private func refreshHolidays() async {
        let now = Date()
        let calendar = Calendar.current
        let year = calendar.component(.year, from: now)
        var wanted: Set<Int> = [year]
        if calendar.component(.month, from: now) == 12 { wanted.insert(year + 1) }
        let missing = wanted.subtracting(holidayYears)
        guard !missing.isEmpty else { return }
        var list = holidayList.filter { wanted.contains(Int($0.date.prefix(4)) ?? 0) }
        for year in missing.sorted() {
            guard let fetched = await PublicFeeds.holidays(year: year) else { continue }
            list += fetched
            holidayYears.insert(year)
        }
        holidayList = list
        defaults.set(try? JSONEncoder().encode(list), forKey: Key.holidayCache)
    }

    private func refreshOnThisDay() async {
        let now = Date()
        let parts = Calendar.current.dateComponents([.month, .day], from: now)
        let key = "\(parts.month ?? 0)-\(parts.day ?? 0)"
        if todayEventDay == key, todayEvent != nil { return }
        if let data = defaults.data(forKey: Key.onThisDayCache),
           let cached = try? JSONDecoder().decode([String: DailyContext.OnThisDay.Event].self, from: data), let event = cached[key] {
            todayEvent = event
            todayEventDay = key
            return
        }
        guard let feed = await PublicFeeds.onThisDay(month: parts.month ?? 1, day: parts.day ?? 1) else { return }
        todayEvent = DailyContext.pick(feed, now: now)
        todayEventDay = key
        if let todayEvent { defaults.set(try? JSONEncoder().encode([key: todayEvent]), forKey: Key.onThisDayCache) }
    }

    // MARK: Weather (WeatherKit, opt-in)

    /// Turning weather on asks for location and fetches once.
    func enableWeather() async {
        weatherOn = true
        askLocationIfNeeded()
        await refreshWeather()
    }

    private func refreshWeather() async {
        guard let location = await currentLocation() else {
            weatherError = locationAuthorized ? "Couldn't find your rough location." : "Location is off for Hope. Allow it in Settings > Hope > Location (Approximate is enough)."
            return
        }
        // Only a rough area leaves the phone.
        let rough = CLLocation(latitude: WorldContext.coarse(location.coordinate.latitude),
                               longitude: WorldContext.coarse(location.coordinate.longitude))
        do {
            let (current, daily, hourly) = try await WeatherService.shared.weather(for: rough, including: .current, .daily, .hourly)
            let today = daily.forecast.first
            let now = Date()
            let rainFrom = current.precipitationIntensity.value > 0 ? nil : hourly.forecast
                .first { $0.date > now && $0.date < now.addingTimeInterval(6 * 3600) && $0.precipitationChance >= 0.5 }?.date
            let weather = WorldContext.Weather(
                condition: current.condition.description,
                temperatureC: current.temperature.converted(to: .celsius).value,
                highC: today?.highTemperature.converted(to: .celsius).value,
                lowC: today?.lowTemperature.converted(to: .celsius).value,
                precipitationChance: today?.precipitationChance,
                fetchedAt: Date(),
                feelsLikeC: current.apparentTemperature.converted(to: .celsius).value,
                uvIndex: current.uvIndex.value,
                rainFrom: rainFrom)
            lastWeather = weather
            weatherError = nil
            if let data = try? JSONEncoder().encode(weather) { defaults.set(data, forKey: Key.lastWeather) }
            if attributionLegal == nil, let attribution = try? await WeatherService.shared.attribution {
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
            guard self.locationAuthorized, self.weatherOn || self.placeOn || self.sunOn || self.airOn else { return }
            await self.refreshIfStale(force: true)
        }
    }
}

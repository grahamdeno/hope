import SwiftUI
import UserNotifications
import HopeCore

/// Local notifications for messages she sends first. Each one says only "Hope": no text, no photo,
/// no preview. Nothing leaves the phone; there are no push notifications.
enum InitiativeNotifications {
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func schedule(id: UUID, at date: Date) {
        let content = UNMutableNotificationContent()
        content.title = "Hope"
        content.body = ""
        content.sound = .default
        content.threadIdentifier = "hope"
        let interval = max(5, date.timeIntervalSinceNow)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: trigger))
    }

    static func cancel(_ ids: [UUID]) {
        let names = ids.map(\.uuidString)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: names)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: names)
    }

    static func clearBadge() {
        UNUserNotificationCenter.current().setBadgeCount(0)
    }
}

/// The settings for her writing first, kept on the phone.
enum InitiativeStore {
    static var settings: InitiativeSettings {
        get {
            UserDefaults.standard.data(forKey: "initiativeSettings").flatMap { try? JSONDecoder().decode(InitiativeSettings.self, from: $0) }
                ?? InitiativeSettings()
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue.normalized), forKey: "initiativeSettings") }
    }
}

/// How often she writes first, as one choice. Each pace is a preset of the daily text and photo ranges.
enum InitiativePace: String, CaseIterable, Identifiable {
    case off, rarely, sometimes, often, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .rarely: "Rarely"
        case .sometimes: "Sometimes"
        case .often: "Often"
        case .custom: "Custom"
        }
    }

    /// Texts and photos a day (min...max) for each preset.
    private var ranges: (texts: ClosedRange<Int>, photos: ClosedRange<Int>)? {
        switch self {
        case .rarely: (1...2, 0...0)
        case .sometimes: (2...4, 0...1)
        case .often: (4...8, 1...2)
        case .off, .custom: nil
        }
    }

    static func of(_ s: InitiativeSettings) -> InitiativePace {
        guard s.enabled else { return .off }
        return [.rarely, .sometimes, .often].first {
            guard let r = $0.ranges else { return false }
            return r.texts == s.textsMin...s.textsMax && r.photos == s.photosMin...s.photosMax
        } ?? .custom
    }

    func apply(to s: inout InitiativeSettings) {
        if self == .off { s.enabled = false; return }
        s.enabled = true
        guard let r = ranges else { return }
        s.textsMin = r.texts.lowerBound
        s.textsMax = r.texts.upperBound
        s.photosMin = r.photos.lowerBound
        s.photosMax = r.photos.upperBound
    }
}

/// She writes first: one "How often" choice. Exact counts, hours and the photo options are under Advanced.
struct InitiativeSettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @State private var settings = InitiativeStore.settings
    @State private var permission: UNAuthorizationStatus?

    var body: some View {
        let pace = InitiativePace.of(settings)
        Form {
            Section {
                Picker("How often", selection: Binding(get: { pace }, set: { $0.apply(to: &settings) })) {
                    ForEach(InitiativePace.allCases.filter { $0 != .custom || pace == .custom }) { Text($0.title).tag($0) }
                }
            } footer: {
                Text(settings.enabled
                     ? "At random times, \(InitiativeHours.label(settings.startHour)) to \(InitiativeHours.label(settings.endHour)), while Hope is open."
                     : "She only replies to you.")
            }
            MorningSettingsSection()
            if permission == .denied, settings.enabled {
                Section {
                    Text("Notifications are off for Hope, so her messages wait in the chat.").font(.footnote)
                }
            }
            Section {
                NavigationLink("Advanced") { InitiativeAdvancedView() }
            }
        }
        .navigationTitle("She writes first")
        .onAppear { settings = InitiativeStore.settings }
        .onChange(of: settings) {
            InitiativeStore.settings = settings
            chat.replanInitiative(context: context)
        }
        .task {
            if settings.enabled { _ = await InitiativeNotifications.requestPermission() }
            permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }
}

/// She writes first > Advanced: the exact daily ranges, her hours, and the photos she sends first.
struct InitiativeAdvancedView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @State private var settings = InitiativeStore.settings
    @AppStorage("surpriseExplicit") private var surpriseExplicit = true
    @AppStorage("surpriseStyleWords") private var surpriseStyleWords = ""
    @AppStorage(HerStash.onKey) private var stashFirst = true
    @State private var morningPhoto = MorningPrep.settings.withPhoto

    var body: some View {
        Form {
            Section {
                Stepper("Texts a day: at least \(settings.textsMin)", value: $settings.textsMin, in: 0...12)
                Stepper("Texts a day: at most \(settings.textsMax)", value: $settings.textsMax, in: 0...12)
                Stepper("Photos a day: at least \(settings.photosMin)", value: $settings.photosMin, in: 0...6)
                Stepper("Photos a day: at most \(settings.photosMax)", value: $settings.photosMax, in: 0...6)
                Stepper("From \(InitiativeHours.label(settings.startHour))", value: $settings.startHour, in: 0...23)
                Stepper("Until \(InitiativeHours.label(settings.endHour))", value: $settings.endHour, in: 1...24)
            } footer: {
                Text("Quiet outside these hours.")
            }
            Section {
                Toggle("Photo with her good-morning message", isOn: $morningPhoto)
                    .onChange(of: morningPhoto) {
                        var m = MorningPrep.settings
                        m.withPhoto = morningPhoto
                        MorningPrep.settings = m
                        MorningPrep.shared.schedule()
                    }
            } footer: {
                Text("Drawn overnight on the charger with your photo model, and checked as an adult like every photo of her.")
            }
            Section {
                Toggle("Send from her secret stash first", isOn: $stashFirst)
                Toggle("Use my style words", isOn: $surpriseExplicit)
                TextField("Style words for photos she sends first", text: $surpriseStyleWords, axis: .vertical)
                    .disabled(!surpriseExplicit)
            } header: {
                Text("Photos she sends first")
            } footer: {
                Text("Her stash is what you load into Her in a video call. Adults only, always.")
            }
        }
        .navigationTitle("Advanced")
        .onAppear { settings = InitiativeStore.settings }
        .onChange(of: settings) {
            InitiativeStore.settings = settings
            chat.replanInitiative(context: context)
        }
    }
}

enum InitiativeHours {
    static func label(_ h: Int) -> String {
        var c = DateComponents()
        c.hour = h % 24
        let date = Calendar.current.date(from: c) ?? Date()
        return h == 24 ? "midnight" : date.formatted(date: .omitted, time: .shortened)
    }
}

/// Her good-morning message (She writes first): on the charger overnight she writes it (and draws a
/// photo), so it's waiting when he opens Hope in the morning with no warm-up.
struct MorningSettingsSection: View {
    @State private var morning = MorningPrep.settings

    private var wakeTime: Binding<Date> {
        Binding(
            get: { MorningMessage.wake(on: Date(), settings: morning) },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                morning.wakeHour = c.hour ?? 7
                morning.wakeMinute = c.minute ?? 0
            })
    }

    var body: some View {
        Section {
            Toggle("Good-morning message", isOn: $morning.enabled)
            if morning.enabled {
                DatePicker("I wake up at", selection: wakeTime, displayedComponents: .hourAndMinute)
            }
        } footer: {
            Text(morning.enabled
                 ? "Written overnight while your phone charges, so it's waiting when you open Hope in the morning. Between 3 and 11 AM."
                 : "No message waiting in the morning.")
        }
        .onAppear { morning = MorningPrep.settings }
        .onChange(of: morning) {
            MorningPrep.settings = morning
            morning = MorningPrep.settings
            MorningPrep.shared.schedule()
        }
    }
}

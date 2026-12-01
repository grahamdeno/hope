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

    /// A picture that finished while he was away. Only "Your photo is ready" (or GIF), never what is in it.
    static func pictureReady(_ work: BackgroundPolicy.Work, id: UUID) {
        let content = UNMutableNotificationContent()
        content.title = BackgroundPolicy.readyNotice(work)
        content.body = ""
        content.sound = .default
        content.threadIdentifier = "pictures"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "picture-\(id.uuidString)", content: content, trigger: nil))
    }

    /// Overnight comic: only "Your comic is ready", never what is in it.
    static func nightlyComicReady(id: UUID) {
        let content = UNMutableNotificationContent()
        content.title = NightlyComic.readyNotice()
        content.body = ""
        content.sound = .default
        content.threadIdentifier = "pictures"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "nightly-ready-\(id.uuidString)", content: content, trigger: nil))
    }

    /// Overnight comic that did not finish by morning. The app offers Finish now; the banner does not say why.
    static func nightlyComicUnfinished(id: UUID) {
        let content = UNMutableNotificationContent()
        content.title = NightlyComic.unfinishedNotice(.outOfTime)
        content.body = ""
        content.sound = .default
        content.threadIdentifier = "pictures"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "nightly-unfinished-\(id.uuidString)", content: content, trigger: nil))
    }

    /// Asks once, when he first starts a picture, so a "ready" notice can reach him.
    static func askIfUndecided() async {
        if await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .notDetermined {
            _ = await requestPermission()
        }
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

struct InitiativeSettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @State private var settings = InitiativeStore.settings
    @AppStorage("surpriseExplicit") private var surpriseExplicit = true
    @AppStorage("surpriseStyleWords") private var surpriseStyleWords = ""
    @State private var permission: UNAuthorizationStatus?

    var body: some View {
        Form {
            Section {
                Toggle("She writes first", isOn: $settings.enabled)
                Stepper("Texts a day: at least \(settings.textsMin)", value: $settings.textsMin, in: 0...12)
                Stepper("Texts a day: at most \(settings.textsMax)", value: $settings.textsMax, in: 0...12)
                Stepper("Photos a day: at least \(settings.photosMin)", value: $settings.photosMin, in: 0...6)
                Stepper("Photos a day: at most \(settings.photosMax)", value: $settings.photosMax, in: 0...6)
                Stepper("From \(hour(settings.startHour))", value: $settings.startHour, in: 0...23)
                Stepper("Until \(hour(settings.endHour))", value: $settings.endHour, in: 1...24)
            } footer: {
                Text("At random times between those hours; quiet outside them. She writes them while Hope is open, so keep it open now and then. The notification says only \"Hope\", never the message.")
            }
            Section {
                Toggle("Use my style words", isOn: $surpriseExplicit)
                TextField("Style words for photos she sends first", text: $surpriseStyleWords, axis: .vertical)
                    .disabled(!surpriseExplicit)
            } header: {
                Text("Photos she sends first")
            } footer: {
                Text("Mostly variations of photos you hearted, otherwise of your recent requests. These words stay on this phone. Adults only, always.")
            }
            if permission == .denied {
                Section {
                    Text("Notifications are off for Hope in iOS Settings, so her messages wait in the chat until you open it.")
                        .font(.footnote)
                }
            }
        }
        .navigationTitle("She writes first")
        .onChange(of: settings) {
            InitiativeStore.settings = settings
            chat.replanInitiative(context: context)
        }
        .task {
            if settings.enabled { _ = await InitiativeNotifications.requestPermission() }
            permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }

    private func hour(_ h: Int) -> String {
        var c = DateComponents()
        c.hour = h % 24
        let date = Calendar.current.date(from: c) ?? Date()
        return h == 24 ? "midnight" : date.formatted(date: .omitted, time: .shortened)
    }
}

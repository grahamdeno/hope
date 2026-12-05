import SwiftUI
import HopeCore

/// Settings > Her > What she notices: one switch per kind of real-world context she can see.
struct WorldContextSettingsView: View {
    @State private var center = WorldContextCenter.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                Toggle("His calendar", isOn: Binding(
                    get: { center.calendarOn && center.calendarAuthorized },
                    set: { on in
                        if on {
                            center.calendarOn = true
                            Task { _ = await center.requestCalendar() }
                        } else {
                            center.calendarOn = false
                        }
                    }))
                Toggle("Phone battery", isOn: Binding(get: { center.batteryOn }, set: { center.batteryOn = $0 }))
            } header: {
                Text("On this phone")
            } footer: {
                Text("Read on the phone and never sent anywhere. She sees what's coming up in the next day and a half, and the battery only when it's low or charging. The time and day are always known.")
            }

            Section {
                Toggle("Weather", isOn: Binding(
                    get: { center.weatherOn },
                    set: { on in
                        if on { Task { await center.enableWeather() } } else { center.disableWeather() }
                    }))
                if center.weatherOn {
                    if let weather = center.lastWeather,
                       let line = WorldContext.weatherLine(weather, now: Date(), fahrenheit: WorldContextCenter.usesFahrenheit) {
                        Text(line.replacingOccurrences(of: "Weather where he is: ", with: ""))
                            .font(.footnote)
                    }
                    if let error = center.weatherError {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    }
                    // Apple Weather attribution, required wherever WeatherKit data is used.
                    if let legal = center.attributionLegal {
                        Button { openURL(legal) } label: {
                            Label("Weather data from Apple Weather", systemImage: "apple.logo")
                                .font(.footnote)
                        }
                    } else {
                        Label("Weather data from Apple Weather", systemImage: "apple.logo")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Uses the internet")
            } footer: {
                Text("Off by default. When on, Hope sends only a rough location (about 11 km) to Apple's weather service, about once an hour while Hope is open. Your chats, photos and anything else never leave the phone. Approximate location is enough.")
            }
        }
        .navigationTitle("What she notices")
        .task { await center.refreshIfStale() }
    }
}

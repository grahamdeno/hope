import SwiftUI
import HopeCore

/// What she notices > Advanced: the less used context switches (the common ones are on WhatSheNoticesPage).
/// Everything except Weather is read on the phone and never sent anywhere.
struct WorldContextSettingsView: View {
    @State private var center = WorldContextCenter.shared
    @State private var hockey = HockeyFeed.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                LabeledContent("Focus now", value: center.focusOn ? (center.focus?.label ?? "No Focus") : "Off")
            } footer: {
                Text("To use Focus, add Hope under iOS Settings > Focus > Focus Filters.")
            }

            Section {
                Toggle("Where you are", isOn: Binding(
                    get: { center.placeOn },
                    set: { on in if on { Task { await center.enablePlace() } } else { center.placeOn = false } }))
                if center.placeOn {
                    spotRow(.home, title: "Home")
                    spotRow(.work, title: "Work")
                    if let error = center.placeError {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("She hears only home, work, out or traveling. Spots stay on this phone.")
            }

            Section {
                Toggle("Reminders due today", isOn: Binding(
                    get: { center.remindersOn && center.remindersAuthorized },
                    set: { on in
                        center.remindersOn = on
                        if on { Task { _ = await center.requestReminders() } }
                    }))
                Toggle("Sunrise, sunset and moon", isOn: Binding(
                    get: { center.sunOn },
                    set: { on in
                        center.sunOn = on
                        if on { Task { await center.refreshIfStale(force: true) } }
                    }))
                Toggle("Phone battery", isOn: Binding(get: { center.batteryOn }, set: { center.batteryOn = $0 }))
            } header: {
                Text("On this phone")
            } footer: {
                Text("Read on this phone only.")
            }

            if center.weatherOn {
            Section {
                Group {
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
                Text("Weather")
            }
            }

            Section {
                NavigationLink {
                    BookPickerView()
                } label: {
                    LabeledContent("What you're reading", value: center.book?.title ?? "None")
                }
                Toggle("Public holidays", isOn: Binding(
                    get: { center.holidaysOn },
                    set: { on in
                        center.holidaysOn = on
                        if on { Task { await center.refreshIfStale(force: true) } }
                    }))
                Toggle("On this day in history", isOn: Binding(
                    get: { center.onThisDayOn },
                    set: { on in
                        center.onThisDayOn = on
                        if on { Task { await center.refreshIfStale(force: true) } }
                    }))
                if center.onThisDayOn, let line = DailyContext.onThisDayLine(center.todayEvent) {
                    Text(line).font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Air quality", isOn: Binding(
                    get: { center.airOn },
                    set: { on in
                        center.airOn = on
                        if on { Task { await center.refreshIfStale(force: true) } }
                    }))
                if center.airOn, let aqi = center.airQuality {
                    Text("US AQI \(aqi) now").font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Public information")
            } footer: {
                Text("Off by default. Free public services; nothing about you is sent.")
            }

            if hockey.isOn, let games = hockey.schedule?.games {
            Section {
                Group {
                    let now = Date()
                    if let last = HockeyContext.lastFinal(games, now: now, within: 7 * 24 * 3600) {
                        if let result = HockeyContext.resultText(last) {
                            Text(result).font(.footnote)
                        }
                        if let url = hockey.highlightsURL(last) {
                            Button { openURL(url) } label: {
                                Label("Watch highlights", systemImage: "play.rectangle")
                            }
                        }
                    }
                    if let next = HockeyContext.next(games, now: now), let start = next.start {
                        Text("Next game: " + start.formatted(date: .abbreviated, time: .shortened))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Capitals")
            }
            }

        }
        .navigationTitle("Advanced")
        .task { await center.refreshIfStale(force: true) }
    }

    @ViewBuilder
    private func spotRow(_ kind: WorldContext.Place, title: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            if center.hasSpot(kind) {
                if center.place == kind { Text("Here now").font(.footnote).foregroundStyle(.secondary) }
                Menu("Saved") {
                    Button("Save where I am now") { Task { await center.saveSpot(kind) } }
                    Button("Forget", role: .destructive) { center.forgetSpot(kind) }
                }
            } else {
                Button("Save where I am") { Task { await center.saveSpot(kind) } }
            }
        }
    }
}

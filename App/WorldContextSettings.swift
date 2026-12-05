import SwiftUI
import HopeCore

/// Settings > Her > What she notices: one switch per kind of real-world context she can see.
/// Everything except Weather is read on the phone and never sent anywhere.
struct WorldContextSettingsView: View {
    @State private var center = WorldContextCenter.shared
    @State private var hockey = HockeyFeed.shared
    @State private var readLinks = LinkReader.enabled
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                Toggle("Focus", isOn: Binding(get: { center.focusOn }, set: { center.focusOn = $0 }))
                if center.focusOn {
                    LabeledContent("Now", value: center.focus?.label ?? "No Focus")
                        .font(.footnote)
                }
            } footer: {
                Text("Add Hope to a Focus in iOS Settings > Focus > (a Focus) > Focus Filters > Hope, and choose what kind it is. She keeps replies short during a Focus, and holds her own messages during Work, Sleep and Driving.")
            }

            Section {
                Toggle("Where he is", isOn: Binding(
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
                Text("She hears only \"at home\", \"at work\", \"out\" or \"traveling\". Stand at home or work and tap Save here; the spot stays on this phone and is never sent. Checked while Hope is open.")
            }

            Section {
                Toggle("His calendar", isOn: Binding(
                    get: { center.calendarOn && center.calendarAuthorized },
                    set: { on in
                        center.calendarOn = on
                        if on { Task { _ = await center.requestCalendar() } }
                    }))
                Toggle("Reminders due today", isOn: Binding(
                    get: { center.remindersOn && center.remindersAuthorized },
                    set: { on in
                        center.remindersOn = on
                        if on { Task { _ = await center.requestReminders() } }
                    }))
                if center.healthAvailable {
                    Toggle("Sleep, steps and workouts", isOn: Binding(
                        get: { center.healthOn },
                        set: { on in
                            center.healthOn = on
                            if on { Task { await center.requestHealth() } }
                        }))
                }
                Toggle("What he's listening to", isOn: Binding(
                    get: { center.musicOn && center.musicAuthorized },
                    set: { on in
                        center.musicOn = on
                        if on { Task { await center.requestMusic() } }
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
                Text("Read on the phone and never sent anywhere. Calendar covers the next day and a half. Health is read only (Hope never writes to it). Music is the song playing in the Music app. Battery only when it's low or charging. The time and day are always known.")
            }

            Section {
                Toggle("Let her add reminders and events", isOn: Binding(
                    get: { center.actionsReady },
                    set: { on in
                        if on { Task { await center.requestActions() } } else { center.actionsOn = false }
                    }))
            } header: {
                Text("What she can do")
            } footer: {
                Text("When you ask, she offers a reminder or calendar event as a card in the chat. Nothing is saved until you tap Add. Saved only on this phone, in your own Reminders and Calendar.")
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
                Text("Off by default. When on, Hope sends only a rough location (about 11 km) to Apple's weather service, about once an hour while Hope is open. Your chats, photos and anything else never leave the phone.")
            }

            Section {
                NavigationLink {
                    BookPickerView()
                } label: {
                    LabeledContent("What he's reading", value: center.book?.title ?? "None")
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
                Text("Each is off by default and asks a free public service, with nothing about you: US holidays (Nager.Date, once a year), one gentle moment from history each day (Wikipedia; violent or grim events are skipped), air quality for a rough area of about 11 km (Open-Meteo, at most hourly, mentioned only when it's poor), and book search on Open Library with only the words you type.")
            }

            Section {
                Toggle("Read links I send", isOn: Binding(get: { readLinks }, set: { readLinks = $0; LinkReader.enabled = $0 }))
            } footer: {
                Text("Off by default. When on, a web page you send her (+ > Link, or Share > Hope on a page with no photo or video) is fetched once, only that page, so she can read it and talk about it. Nothing about you is sent; a short opening stays in her mind for two hours.")
            }

            Section {
                Toggle("Capitals games", isOn: Binding(
                    get: { hockey.isOn },
                    set: { on in
                        hockey.isOn = on
                        if on { Task { await hockey.refreshIfStale(force: true) } }
                    }))
                if hockey.isOn, let games = hockey.schedule?.games {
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
            } footer: {
                Text("Off by default. When on, Hope reads the Capitals' public schedule and scores from the NHL a few times a day (more often around game time), so she knows the results and the next game. Nothing about you is sent. Highlights open on nhl.com in Safari.")
            }

            Section {
                Text("To have her react to a picture from your library, tap + in the chat, then Photos. Only the picture you pick is used, and it stays inside Hope.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("What she notices")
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

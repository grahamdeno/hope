import SwiftUI
import SwiftData
import HopeCore

/// His mood emoji set, on the phone only (UserDefaults). Starts with `MoodEmoji.starters`.
enum MoodEmojiStore {
    private static let key = "moodEmoji"

    static var entries: [MoodEmoji.Entry] {
        get {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([MoodEmoji.Entry].self, from: $0) }
                ?? MoodEmoji.starters
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
}

/// Her details sheet > Info, styled like a Messages contact's Info page: rounded cards of her dates, the
/// switches for what she notices and what she can do, his mood emoji, her profile file, and a red danger zone.
/// Every part of what used to be Settings opens from a row here (the chat has no gear any more).
struct HerInfoCards: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Query private var relationships: [Relationship]
    @Query(sort: \DatedMemory.date) private var dated: [DatedMemory]
    @State private var center = WorldContextCenter.shared
    @State private var hockey = HockeyFeed.shared
    @State private var initiative = InitiativeStore.settings
    @State private var readLinks = LinkReader.enabled
    @State private var emoji = MoodEmojiStore.entries
    @AppStorage("showPose") private var showPose = true
    @State private var confirmPhotos = false
    @State private var confirmMemories = false
    @State private var doneNote: String?

    /// Her yearly dates: birthdays and anniversaries she keeps.
    private var yearly: [DatedMemory] {
        dated.filter { $0.kind == .birthday || $0.kind == .anniversary }
    }

    var body: some View {
        // The app is her (his words): what used to be Settings lives here, one row per part of her.
        Section {
            herRow("Her mind", detail: "Her chat model and downloads", symbol: "brain.head.profile", tint: .purple) {
                ModelSettingsView()
            }
            herRow("Her camera", detail: "Photo model, photo quality, start fresh", symbol: "camera.fill", tint: .orange) {
                PhotoSettingsView()
            }
            herRow("Her voice", detail: "Voice, speed, read aloud", symbol: "waveform", tint: .red) {
                HerVoiceSettingsView()
            }
            herRow("Her memory", detail: "Memories, storage, backup and her profile", symbol: "archivebox.fill", tint: .blue) {
                HerMemoryPage()
            }
            herRow("She writes first", detail: "Her own messages and photos", symbol: "envelope.fill", tint: .green) {
                InitiativeSettingsView()
            }
            herRow("What she makes", detail: "GIFs, nightly comic, what she shows you", symbol: "paintpalette.fill", tint: .pink) {
                StudioSettingsView()
            }
            herRow("Between us", detail: "Lock, decoy journal, intruder photos", symbol: "lock.fill", tint: .gray) {
                PhonePrivacySettingsView()
            }
        }

        if !yearly.isEmpty {
            Section {
                ForEach(yearly) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.kind.label).font(.footnote).foregroundStyle(.secondary)
                            Text(item.date.formatted(.dateTime.month(.wide).day())).font(.title3)
                            if !item.text.isEmpty {
                                Text(item.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer()
                        Image(systemName: "calendar").foregroundStyle(.secondary)
                    }
                }
            }
        }

        Section {
            Toggle("Weather", isOn: Binding(
                get: { center.weatherOn },
                set: { on in if on { Task { await center.enableWeather() } } else { center.disableWeather() } }))
            Toggle("Your calendar", isOn: Binding(
                get: { center.calendarOn && center.calendarAuthorized },
                set: { on in
                    center.calendarOn = on
                    if on { Task { _ = await center.requestCalendar() } }
                }))
            if center.healthAvailable {
                Toggle("Sleep, steps and workouts", isOn: Binding(
                    get: { center.healthOn },
                    set: { on in
                        center.healthOn = on
                        if on { Task { await center.requestHealth() } }
                    }))
            }
            Toggle("What you're listening to", isOn: Binding(
                get: { center.musicOn && center.musicAuthorized },
                set: { on in
                    center.musicOn = on
                    if on { Task { await center.requestMusic() } }
                }))
            Toggle("Focus", isOn: Binding(get: { center.focusOn }, set: { center.focusOn = $0 }))
            Toggle("Capitals games", isOn: Binding(
                get: { hockey.isOn },
                set: { on in
                    hockey.isOn = on
                    if on { Task { await hockey.refreshIfStale(force: true) } }
                }))
            Toggle("Read links I send", isOn: $readLinks)
            NavigationLink("More of what she notices") { WorldContextSettingsView() }
        } header: {
            Text("What she notices")
        } footer: {
            Text("Weather, Capitals games and links use the internet (off by default; nothing about you is sent). The rest is read on this phone only.")
        }
        .onChange(of: readLinks) { _, on in LinkReader.enabled = on }

        Section {
            Toggle("Add reminders and events", isOn: Binding(
                get: { center.actionsReady },
                set: { on in
                    if on { Task { await center.requestActions() } } else { center.actionsOn = false }
                }))
            Toggle("Photos in the chat", isOn: $showPose)
            Toggle("She writes first", isOn: $initiative.enabled)
        } header: {
            Text("What she can do")
        } footer: {
            Text("Reminders and events wait for your Add tap. Photos in the chat: a photo comes when she describes how she's posing. She writes first: her own messages while Hope is open; the rest is in She writes first above.")
        }
        .onChange(of: initiative) {
            InitiativeStore.settings = initiative
            chat.replanInitiative(context: context)
        }

        Section {
            ForEach(emoji) { entry in
                HStack(spacing: 14) {
                    Text(entry.emoji).font(.title2)
                    Text(entry.meaning).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            NavigationLink("Edit mood emoji") { MoodEmojiEditor(entries: $emoji) }
        } header: {
            Text("Mood emoji")
        } footer: {
            Text("Send just one of these and she answers that mood. An emoji inside a normal message stays a normal emoji.")
        }

        HerProfileSection()

        Section {
            Button("Start fresh with her photos", role: .destructive) { confirmPhotos = true }
                .foregroundStyle(.red)
            Button("Clear her memories", role: .destructive) { confirmMemories = true }
                .foregroundStyle(.red)
            if let doneNote { Text(doneNote).font(.footnote) }
        } footer: {
            Text("Start fresh with her photos: forgets the kept look and the \"less of this\" words; your photos stay. Clear her memories: deletes what she remembers and her summary; your chat, her persona and her photos stay.")
        }
        .confirmationDialog("Start fresh with her photos?", isPresented: $confirmPhotos, titleVisibility: .visible) {
            Button("Start fresh", role: .destructive) {
                ChatController.forgetLook(context: context)
                ChatController.forgetRejected(context: context)
                doneNote = "Her next photos start fresh."
            }
        } message: {
            Text("Her photos stay. New ones get a new random look and forget what you redrew or deleted.")
        }
        .confirmationDialog("Clear everything she remembers?", isPresented: $confirmMemories, titleVisibility: .visible) {
            Button("Clear her memories", role: .destructive) { clearMemories() }
        } message: {
            Text("This can't be undone. Your chat and her persona stay.")
        }
    }

    private func herRow<Destination: View>(_ title: String, detail: String, symbol: String, tint: Color,
                                           @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tint.gradient, in: .rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func clearMemories() {
        try? context.delete(model: RememberedFact.self)
        let relationship = Relationship.current(in: context)
        relationship.summary = ""
        relationship.summaryUpdatedAt = nil
        try? context.save()
        doneNote = "Her memories were cleared."
    }
}

/// Edit his mood emoji: one emoji and what it means per row.
struct MoodEmojiEditor: View {
    @Binding var entries: [MoodEmoji.Entry]

    var body: some View {
        Form {
            Section {
                ForEach($entries) { $entry in
                    HStack(spacing: 12) {
                        TextField("🙂", text: $entry.emoji)
                            .font(.title2)
                            .frame(width: 44)
                            .multilineTextAlignment(.center)
                        TextField("What it means", text: $entry.meaning, axis: .vertical)
                    }
                }
                .onDelete { entries.remove(atOffsets: $0) }
                .onMove { entries.move(fromOffsets: $0, toOffset: $1) }
                Button("Add one", systemImage: "plus") {
                    entries.append(MoodEmoji.Entry(emoji: "", meaning: ""))
                }
            } footer: {
                Text("Kept on this phone only. She sees the meaning only when your whole message is that one emoji.")
            }
            Section {
                Button("Back to the starter set") { entries = MoodEmoji.starters }
            }
        }
        .navigationTitle("Mood emoji")
        .toolbar { EditButton() }
        .onChange(of: entries) { MoodEmojiStore.entries = entries }
    }
}

/// Her memory: what she remembers, the room it takes on the phone, and the backup of everything.
struct HerMemoryPage: View {
    var body: some View {
        Form {
            Section {
                NavigationLink("What she remembers") { MemoryView() }
                NavigationLink("Storage") { StorageView() }
                NavigationLink("Backup") { BackupView() }
            } footer: {
                Text("Her profile (import, save, undo) is on her Info page.")
            }
        }
        .navigationTitle("Her memory")
    }
}

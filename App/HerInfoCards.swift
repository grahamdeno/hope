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
    @State private var confirmPhotos = false
    @State private var confirmMemories = false
    @State private var doneNote: String?

    /// Her yearly dates: birthdays and anniversaries she keeps.
    private var yearly: [DatedMemory] {
        dated.filter { $0.kind == .birthday || $0.kind == .anniversary }
    }

    /// Opens one of her photos (or nil: just the chat) and closes the sheet.
    var jump: (UUID?) -> Void

    @Query(filter: #Predicate<ChatMessage> { $0.isSetup == false && $0.imageFileName != nil },
           sort: \ChatMessage.createdAt, order: .reverse) private var photoMessages: [ChatMessage]
    @Query(sort: [SortDescriptor(\Room.order), SortDescriptor(\Room.createdAt)]) private var rooms: [Room]
    @Query private var books: [LiteratureStory]
    @Query private var comics: [Comic]
    /// The chip or cover he tapped; the details page pushes it (navigationDestination can't sit inside a List).
    @Binding var open: Place?

    init(jump: @escaping (UUID?) -> Void, open: Binding<Place?>) {
        self.jump = jump
        self._open = open
    }

    /// Where a chip or cover goes (buttons, so several fit in one row).
    enum Place: String, Identifiable, Hashable {
        case photos, captioned, gifs, found, bookshelf, comics, afterDark
        var id: String { rawValue }
    }

    /// Her latest four photos (not GIFs), for the strip.
    private var recent: [ChatMessage] {
        Array(photoMessages.lazy.filter { $0.role == .assistant && !$0.imageIsAnimated }.prefix(4))
    }

    /// How many What she notices switches are on, for the one-line summary.
    private var noticesOn: [String] {
        var on: [String] = []
        if center.weatherOn { on.append("weather") }
        if center.calendarOn && center.calendarAuthorized { on.append("calendar") }
        if center.healthAvailable && center.healthOn { on.append("health") }
        if center.musicOn && center.musicAuthorized { on.append("music") }
        if center.focusOn { on.append("Focus") }
        if hockey.isOn { on.append("Caps") }
        if readLinks { on.append("links") }
        return on
    }

    var body: some View {
        // One scrolling page, grouped like a Contacts card (his approved mockup): no tabs hiding things.
        Section {
            if !recent.isEmpty {
                Button { open = .photos } label: {
                    HStack(spacing: 3) {
                        ForEach(recent) { message in
                            RecentPhotoTile(fileName: message.imageFileName ?? "")
                        }
                        ForEach(0..<max(0, 4 - recent.count), id: \.self) { _ in
                            Color.clear.aspectRatio(1, contentMode: .fit)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 12))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Her photos")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("All her photos", .photos)
                    chip("Captioned", .captioned)
                    chip("GIFs", .gifs)
                    chip("Found", .found)
                }
            }
        } header: {
            Text("Photos").sheetHeading()
        }

        Section {
            HStack(spacing: 10) {
                cover("Bookshelf", detail: count(books.count, "book"), colors: [Color(red: 0.48, green: 0.42, blue: 0.35), Color(red: 0.25, green: 0.21, blue: 0.19)], symbol: "books.vertical.fill", .bookshelf)
                cover("Comics", detail: count(comics.count, "comic"), colors: [Color(red: 0.31, green: 0.42, blue: 0.53), Color(red: 0.15, green: 0.18, blue: 0.25)], symbol: "rectangle.split.2x2.fill", .comics)
                if FeatureFlags.eroticLiteratureOn {
                    cover("After Dark", detail: "Her stories", colors: [Color(red: 0.35, green: 0.23, blue: 0.37), Color(red: 0.14, green: 0.10, blue: 0.17)], symbol: "moon.stars.fill", .afterDark)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Her library").sheetHeading()
        }

        Section {
            herRow("Memories", detail: "What she remembers about you", symbol: "brain", tint: .blue) {
                MemoryView()
            }
            herRow("Rooms", detail: roomsLine, symbol: "house.fill", tint: .teal) {
                RoomsView()
            }
            herRow("Who she is", detail: "Persona, her dates and her profile", symbol: "person.text.rectangle.fill", tint: .indigo) {
                WhoSheIsPage()
            }
            herRow("Mood emoji", detail: emoji.prefix(6).map(\.emoji).joined(separator: " "), symbol: "face.smiling.inverse", tint: .yellow) {
                MoodEmojiEditor(entries: $emoji)
            }
        } header: {
            Text("Between you two").sheetHeading()
        }

        Section {
            herRow("Her mind", detail: "Her chat model and downloads", symbol: "brain.head.profile", tint: .purple) {
                ModelSettingsView()
            }
            herRow("Her camera", detail: "Photo model, photo quality", symbol: "camera.fill", tint: .orange) {
                PhotoSettingsView()
            }
            herRow("Her voice", detail: "Voice, speed, read aloud", symbol: "waveform", tint: .red) {
                HerVoiceSettingsView()
            }
            herRow("Jobs", detail: JobCenter.shared.board.queue.isEmpty ? "Nothing running" : (JobCenter.shared.board.capsuleLine ?? "Working"),
                   symbol: "paintbrush.pointed.fill", tint: .gray) {
                JobsView()
            }
        } header: {
            Text("How she works").sheetHeading()
        }

        Section {
            herRow("She writes first", detail: "Her own messages and photos", symbol: "envelope.fill", tint: .green) {
                InitiativeSettingsView()
            }
            herRow("What she makes", detail: "GIFs, nightly comic, what she shows you", symbol: "paintpalette.fill", tint: .pink) {
                StudioSettingsView()
            }
            herRow("What she notices", detail: noticesOn.isEmpty ? "All off" : "\(noticesOn.count) on: " + noticesOn.joined(separator: ", "),
                   symbol: "sun.max.fill", tint: .cyan) {
                WhatSheNoticesPage()
            }
        } header: {
            Text("What she does on her own").sheetHeading()
        }

        Section {
            herRow("Between us", detail: "Lock, auto-lock, decoy, intruder photos", symbol: "lock.fill", tint: .gray) {
                PhonePrivacySettingsView()
            }
            herRow("Storage and backup", detail: "Space used, encrypted backup", symbol: "externaldrive.fill", tint: Color(white: 0.4)) {
                HerMemoryPage()
            }
        } header: {
            Text("Privacy").sheetHeading()
        }

        Section {
            Button("Start fresh with her photos", role: .destructive) { confirmPhotos = true }
                .font(.body.weight(.semibold))
                .foregroundStyle(SheetText.danger)
                .frame(maxWidth: .infinity)
            Button("Clear her memories", role: .destructive) { confirmMemories = true }
                .font(.body.weight(.semibold))
                .foregroundStyle(SheetText.danger)
                .frame(maxWidth: .infinity)
            if let doneNote { Text(doneNote).font(.footnote) }
        } footer: {
            Text("Start fresh with her photos: forgets the kept look and the \"less of this\" words; your photos stay. Clear her memories: deletes what she remembers and her summary; your chat, her persona and her photos stay.").sheetNote()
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

    private var roomsLine: String {
        let names = rooms.prefix(3).map(\.name)
        return names.isEmpty ? "Where you are together" : names.joined(separator: ", ")
    }

    private func count(_ n: Int, _ word: String) -> String { n == 1 ? "1 \(word)" : "\(n) \(word)s" }

    private func chip(_ title: String, _ place: Place) -> some View {
        Button(title) { open = place }
            .font(.subheadline)
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.white.opacity(0.12), in: Capsule())
            .buttonStyle(.borderless)
    }

    private func cover(_ title: String, detail: String, colors: [Color], symbol: String, _ place: Place) -> some View {
        Button { open = place } label: {
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay(Image(systemName: symbol).font(.title2).foregroundStyle(.white.opacity(0.85)))
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("\(title), \(detail)")
    }

    @ViewBuilder static func destination(_ place: Place, herName: String, jump: @escaping (UUID?) -> Void) -> some View {
        switch place {
        case .photos: ChatGalleryView(showsDone: false) { id in jump(id) }
        case .captioned: CaptionedPhotosView(shelf: .stills)
        case .gifs: CaptionedPhotosView(shelf: .gifs)
        case .found: FoundGalleryView(herName: herName, onShared: { jump(nil) }, showsDone: false)
        case .bookshelf: LiteratureLibraryView()
        case .comics: ComicsListView()
        case .afterDark: LiteratureLibraryView(filter: .afterDark)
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
                Text("Kept on this phone only. She sees the meaning only when your whole message is that one emoji.").sheetNote()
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
                Text("Her profile (import, save, undo) is under Who she is on her profile.").sheetNote()
            }
        }
        .navigationTitle("Storage and backup")
    }
}

/// Her profile sheet > Who she is: persona, her yearly dates and her profile file.
struct WhoSheIsPage: View {
    @Query(sort: \DatedMemory.date) private var dated: [DatedMemory]

    private var yearly: [DatedMemory] {
        dated.filter { $0.kind == .birthday || $0.kind == .anniversary }
    }

    var body: some View {
        Form {
            Section {
                NavigationLink { PersonaEditor() } label: { Label("Persona", systemImage: "person.text.rectangle") }
            }
            if !yearly.isEmpty {
                Section("Her dates") {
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
                NavigationLink { HerProfileView() } label: { Label("Her profile file", systemImage: "doc.badge.arrow.up") }
            } footer: {
                Text("Import, save or undo her personal details only.").sheetNote()
            }
        }
        .navigationTitle("Who she is")
    }
}

/// Her profile sheet > What she notices: every switch for what she notices and what she can do.
struct WhatSheNoticesPage: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @State private var center = WorldContextCenter.shared
    @State private var hockey = HockeyFeed.shared
    @State private var initiative = InitiativeStore.settings
    @State private var readLinks = LinkReader.enabled

    var body: some View {
        Form {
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
            Text("What she notices").sheetHeading()
        } footer: {
            Text("Weather, Capitals games and links use the internet (off by default; nothing about you is sent). The rest is read on this phone only.").sheetNote()
        }
        .onChange(of: readLinks) { _, on in LinkReader.enabled = on }

        Section {
            Toggle("Add reminders and events", isOn: Binding(
                get: { center.actionsReady },
                set: { on in
                    if on { Task { await center.requestActions() } } else { center.actionsOn = false }
                }))
            Toggle("She writes first", isOn: $initiative.enabled)
        } header: {
            Text("What she can do").sheetHeading()
        } footer: {
            Text("Reminders and events wait for your Add tap. Photos in the chat come only from the camera beside the message box. She writes first: her own messages while Hope is open; the rest is in She writes first above.").sheetNote()
        }
        .onChange(of: initiative) {
            InitiativeStore.settings = initiative
            chat.replanInitiative(context: context)
        }

        }
        .navigationTitle("What she notices")
    }
}

/// One of her latest photos in the profile strip (a small thumbnail, loaded off the main thread).
struct RecentPhotoTile: View {
    let fileName: String
    @State private var image: UIImage?

    var body: some View {
        Color(white: 0.2)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()
            .task(id: fileName) {
                let url = Storage.imagesDirectory.appending(path: fileName)
                image = await Task.detached(priority: .utility) {
                    UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 240, height: 240))
                }.value
            }
    }
}


/// Readable text on her glass sheet (his note: red on light glass and gray footers were hard to read).
/// `.primary` is white on the dark sheet and black where a page is pushed in light mode.
enum SheetText {
    /// A brighter red than the system one, so a destructive row stands out on dark glass.
    static let danger = Color(red: 1.0, green: 0.42, blue: 0.40)
}

extension View {
    /// Section footer on her sheet: brighter than the default gray.
    func sheetNote() -> some View {
        font(.footnote).foregroundStyle(Color.primary.opacity(0.82))
    }

    /// Section header on her sheet: brighter than the default gray.
    func sheetHeading() -> some View {
        font(.footnote.weight(.semibold)).foregroundStyle(Color.primary.opacity(0.78))
    }
}

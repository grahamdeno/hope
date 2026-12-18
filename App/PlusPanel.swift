import SwiftUI
import SwiftData
import MediaPlayer
import UniformTypeIdentifiers
import HopeCore

/// The + by the text box, Messages-style: a tall glass panel with one row per thing to send her, each a
/// colored round icon and a large label. Picking one closes the panel first, then starts it.
struct PlusPanel: View {
    let items: [ComposerAction]
    let onPick: (ComposerAction) -> Void
    /// The main chat's mood emoji shortcuts (his request: he forgets which emoji means what). Set, a row of
    /// his emoji with their meanings sits on top; one tap sends that emoji on its own. Nil hides the row.
    var onMood: ((String) -> Void)? = nil
    @State private var moods = MoodEmoji.shortcuts(MoodEmojiStore.entries)
    @State private var editingMoods = false
    @State private var editEntries = MoodEmojiStore.entries

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if let onMood {
                    moodRow(onMood)
                }
                ForEach(items) { item in
                    Button { onPick(item) } label: {
                        HStack(spacing: 18) {
                            Image(systemName: item.systemImage)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 52, height: 52)
                                .background(item.tint.gradient, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.title2).foregroundStyle(.primary)
                                if !item.subtitle.isEmpty {
                                    Text(item.subtitle).font(.footnote).foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 18)
        }
        .scrollBounceBehavior(.basedOnSize)
        .sheet(isPresented: $editingMoods, onDismiss: {
            moods = MoodEmoji.shortcuts(MoodEmojiStore.entries)
        }) {
            NavigationStack {
                MoodEmojiEditor(entries: $editEntries)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { Button("Done") { editingMoods = false } }
                    }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.ultraThinMaterial)
        .presentationCornerRadius(32)
    }
}

extension PlusPanel {
    /// His mood emoji, each with what it means, in one swipeable row. A tap sends the emoji alone, which is
    /// what tells her the mood (`MoodEmoji.noteLine`). Edit opens the same editor as her sheet's Mood emoji.
    @ViewBuilder
    fileprivate func moodRow(_ send: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("My mood").font(.headline)
                Text("Tap one to send it on its own").font(.footnote).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(moods.isEmpty ? "Add" : "Edit") {
                    editEntries = MoodEmojiStore.entries
                    editingMoods = true
                }
                .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 22)
            if moods.isEmpty {
                Text("No mood emoji yet. Add some and they show here.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 22)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(moods) { entry in
                            Button {
                                send(entry.emoji.trimmingCharacters(in: .whitespacesAndNewlines))
                            } label: {
                                VStack(spacing: 6) {
                                    Text(entry.emoji.trimmingCharacters(in: .whitespacesAndNewlines))
                                        .font(.system(size: 34))
                                    Text(entry.meaning.trimmingCharacters(in: .whitespacesAndNewlines))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                        .lineLimit(3)
                                        .frame(maxWidth: .infinity, alignment: .top)
                                }
                                .frame(width: 104, height: 112, alignment: .top)
                                .padding(.vertical, 10)
                                .padding(.horizontal, 6)
                                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Send \(entry.emoji): \(entry.meaning)")
                        }
                    }
                    .padding(.horizontal, 22)
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.bottom, 10)
    }
}

/// What the chat's + panel opens beyond Camera, Photos and Voice note (those live in the composer).
@MainActor
@Observable
final class PlusMenuModel {
    var pickingSong = false
    var askingLink = false
    var linkText = ""
    var pickingBook = false
    var schedulingLater = false
    var choosingTalk = false
    /// A short line under the chat for a moment ("She has the page", "Scheduled for 9:00 PM").
    var note: String?
    var failure: String?
    var reading = false

    func show(_ text: String) {
        note = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if self?.note == text { self?.note = nil }
        }
    }

    /// The panel rows the chat adds: Song, Link, Send her a book, Send later.
    func actions(herName: String) -> [ComposerAction] {
        [
            ComposerAction(title: "Song", systemImage: "music.note", subtitle: "Share a song; she reacts", tint: .pink) { [weak self] in
                self?.pickingSong = true
            },
            ComposerAction(title: "Link", systemImage: "link", subtitle: "A page for her to read and talk about", tint: .blue) { [weak self] in
                self?.linkText = QuickLinkGrab.clipboardText() ?? ""
                self?.askingLink = true
            },
            ComposerAction(title: "Send her a book", systemImage: "books.vertical.fill", subtitle: "PDF, EPUB or text, for her library", tint: .brown) { [weak self] in
                self?.pickingBook = true
            },
            ComposerAction(title: "Send later", systemImage: "clock.fill", subtitle: "Write it now, it goes at the time you pick", tint: .cyan) { [weak self] in
                self?.schedulingLater = true
            },
            // The hard switch (his request): one tap holds her on thoughtful (Claude when his key is saved).
            ComposerAction(title: TalkModeCenter.shared.hardThoughtful ? "End thoughtful talk" : "Thoughtful talk",
                           systemImage: "lightbulb.max.fill",
                           subtitle: TalkModeCenter.shared.hardThoughtful ? "Back to Auto" : (ThinkingCloudCenter.shared.ready ? "Every message from now goes to Claude until you end it" : "She stays thoughtful until you end it"),
                           tint: .teal) { [weak self] in
                TalkModeCenter.shared.toggleHardThoughtful()
                self?.show(TalkModeCenter.shared.hardThoughtful ? "Thoughtful talk is on" : "Thoughtful talk ended")
            },
            // Talk mode: passionate or thoughtful, chosen on its own (Auto) or held by him.
            ComposerAction(title: "Talk mode", systemImage: "brain.head.profile", subtitle: TalkModeCenter.shared.subtitle, tint: .indigo) { [weak self] in
                self?.choosingTalk = true
            },
        ]
    }
}

/// The sheets behind the + panel's Song, Link, Send her a book and Send later rows. `send` posts his
/// message in the chat as if he typed it (she answers it as usual).
struct PlusMenuSheets: ViewModifier {
    @Bindable var model: PlusMenuModel
    let herName: String
    let send: (String) -> Void
    @Environment(\.modelContext) private var context

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $model.pickingSong) {
                SongPicker { song in
                    model.pickingSong = false
                    if let song { send(song) }
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $model.askingLink) {
                LinkSendSheet(text: $model.linkText, herName: herName) { url in
                    model.askingLink = false
                    sendLink(url)
                }
            }
            .fileImporter(isPresented: $model.pickingBook, allowedContentTypes: BookImporter.types) { result in
                guard case .success(let url) = result else { return }
                Task { await sendBook(url) }
            }
            .confirmationDialog("Talk mode", isPresented: $model.choosingTalk, titleVisibility: .visible) {
                ForEach(TalkMode.Choice.allCases, id: \.self) { choice in
                    Button(choice == TalkModeCenter.shared.choice ? "\(choice.title) ✓" : choice.title) {
                        TalkModeCenter.shared.choice = choice
                        model.show(choice == .auto ? "Talk mode: Auto" : "Talk mode held on \(choice.title.lowercased())")
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Auto lets \(herName) move between passionate and thoughtful as the conversation turns. Pick one to hold it.")
            }
            .sheet(isPresented: $model.schedulingLater) {
                SendLaterSheet(herName: herName) { at in
                    model.schedulingLater = false
                    model.show("Scheduled for \(at.formatted(date: .abbreviated, time: .shortened))")
                }
            }
    }

    /// A media link goes to Found as before; any other page she reads (when that switch is on).
    private func sendLink(_ url: URL) {
        if FoundMedia.loneMediaLink(url.absoluteString) != nil {
            FoundMediaCenter.shared.grab(url, context: context)
            return
        }
        guard LinkReader.enabled else {
            model.failure = LinkReader.Problem.off.localizedDescription
            return
        }
        model.reading = true
        Task { @MainActor in
            defer { model.reading = false }
            do {
                let page = try await LinkReader.read(url)
                WorldContextCenter.shared.rememberSent(page.noteLine, hours: LinkPage.keepHours)
                send(LinkPage.chatText(title: page.title, url: page.url))
            } catch {
                model.failure = error.localizedDescription
            }
        }
    }

    /// Into HER library (the Literature shelf), then a message so she knows it's there.
    private func sendBook(_ url: URL) async {
        switch await BookImporter.importFile(url, context: context) {
        case .saved(let story):
            let paragraphs = story.body.components(separatedBy: "\n\n")
            let opening = LinkPage.excerpt(paragraphs, words: LibraryImport.alongWords)
            WorldContextCenter.shared.rememberSent(LinkPage.bookLine(title: story.title, author: story.author, opening: opening),
                                                   hours: LinkPage.keepHours)
            send("I put a book in your library: \(story.title)" + (story.author.isEmpty ? "" : " by \(story.author)"))
        case .failed(let message):
            model.failure = message
        }
    }
}

/// Link: the copied link is filled in; he can type or paste another.
struct LinkSendSheet: View {
    @Binding var text: String
    let herName: String
    let onSend: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var readingOn = LinkReader.enabled
    @FocusState private var focused: Bool

    private var url: URL? { LinkPage.readableURL(text) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Paste or type a link", text: $text, axis: .vertical)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                } footer: {
                    Text("A photo, GIF or video link goes to Found. Any other page: \(herName) reads only that page and talks about it with you.")
                }
                Section {
                    Toggle("Read links I send", isOn: $readingOn)
                } footer: {
                    Text("Off by default. When on, Hope fetches only the page you send, once, from this phone. Nothing about you is sent, and only a short opening of the page stays in her mind for two hours.")
                }
            }
            .navigationTitle("Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { if let url { onSend(url) } }.disabled(url == nil)
                }
            }
            .onChange(of: readingOn) { _, on in LinkReader.enabled = on }
            .onAppear { focused = text.isEmpty }
        }
        .presentationDetents([.medium])
        .presentationBackground(.ultraThinMaterial)
    }
}

/// The Music app's picker (his library, including songs added from Apple Music). Only the song's title,
/// artist and album are used, as his message; nothing is played or sent anywhere.
struct SongPicker: UIViewControllerRepresentable {
    let onFinish: (String?) -> Void

    func makeUIViewController(context: Context) -> MPMediaPickerController {
        let picker = MPMediaPickerController(mediaTypes: .music)
        picker.allowsPickingMultipleItems = false
        picker.showsCloudItems = true
        picker.prompt = "Share a song with her"
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: MPMediaPickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, MPMediaPickerControllerDelegate {
        let onFinish: (String?) -> Void
        init(onFinish: @escaping (String?) -> Void) { self.onFinish = onFinish }

        func mediaPicker(_ picker: MPMediaPickerController, didPickMediaItems collection: MPMediaItemCollection) {
            guard let item = collection.items.first, let title = item.title, !title.isEmpty else { onFinish(nil); return }
            var text = "Listen to this one with me: \"\(title)\""
            if let artist = item.artist, !artist.isEmpty { text += " by \(artist)" }
            if let album = item.albumTitle, !album.isEmpty, album != title { text += " (from \(album))" }
            onFinish(text)
        }

        func mediaPickerDidCancel(_ picker: MPMediaPickerController) { onFinish(nil) }
    }
}

/// A message he wrote to go later, kept on the phone until then.
struct LaterMessage: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var at: Date
}

/// Send later: the queue, in UserDefaults. A due message is sent the next time Hope is open (there are no
/// notifications, so nothing goes while Hope is closed; it goes as soon as he's back).
enum SendLater {
    private static let key = "sendLaterQueue"

    static var all: [LaterMessage] {
        get {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([LaterMessage].self, from: $0) } ?? []
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue.sorted { $0.at < $1.at }), forKey: key)
        }
    }

    static func add(_ text: String, at: Date) {
        all = all + [LaterMessage(text: text, at: at)]
    }

    static func remove(_ id: UUID) {
        all = all.filter { $0.id != id }
    }

    /// Changes one waiting message's words or time (review 2, N29: edit from the pending pill).
    static func update(_ item: LaterMessage) {
        all = all.map { $0.id == item.id ? item : $0 }
    }

    /// "1 scheduled · 9:00 PM": the count and the next time, or nil when nothing waits.
    static func pillText(_ list: [LaterMessage], now: Date = Date()) -> String? {
        guard let next = list.min(by: { $0.at < $1.at }) else { return nil }
        let time = Calendar.current.isDate(next.at, inSameDayAs: now)
            ? next.at.formatted(date: .omitted, time: .shortened)
            : next.at.formatted(date: .abbreviated, time: .shortened)
        return "\(list.count) scheduled · \(time)"
    }

    /// Takes the messages whose time has come, oldest first.
    static func takeDue(now: Date = Date()) -> [LaterMessage] {
        let list = all
        let due = list.filter { $0.at <= now }
        guard !due.isEmpty else { return [] }
        all = list.filter { $0.at > now }
        return due
    }
}

struct SendLaterSheet: View {
    let herName: String
    let onScheduled: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var at = Date().addingTimeInterval(3600)
    @State private var queued = SendLater.all
    @FocusState private var focused: Bool

    private var canSchedule: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && at > Date()
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Message", text: $text, axis: .vertical)
                        .lineLimit(2...8)
                        .focused($focused)
                    DatePicker("Send at", selection: $at, in: Date()...)
                } footer: {
                    Text("It goes to \(herName) at that time if Hope is open, otherwise as soon as you open it.")
                }
                if !queued.isEmpty {
                    Section("Scheduled") {
                        ForEach(queued) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.text).lineLimit(2)
                                Text(item.at.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { offsets in
                            for index in offsets { SendLater.remove(queued[index].id) }
                            queued = SendLater.all
                        }
                    }
                }
            }
            .navigationTitle("Send later")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Schedule") {
                        SendLater.add(text.trimmingCharacters(in: .whitespacesAndNewlines), at: at)
                        onScheduled(at)
                    }
                    .disabled(!canSchedule)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.ultraThinMaterial)
    }
}

/// Review 2, N29: a small pill above the composer while any Send later message waits. Tapping it opens the
/// list, where each one can be edited or cancelled. Reads the same UserDefaults key, so it updates itself.
struct SendLaterPill: View {
    @AppStorage("sendLaterQueue") private var data = Data()
    @State private var showList = false

    private var queued: [LaterMessage] { (try? JSONDecoder().decode([LaterMessage].self, from: data)) ?? [] }

    var body: some View {
        if let text = SendLater.pillText(queued) {
            Button { showList = true } label: {
                Label(text, systemImage: "clock")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.accentTint)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(minHeight: 44)
                    .background(Theme.surfaceRaised, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(text)
            .accessibilityHint("Shows your scheduled messages to edit or cancel.")
            .sheet(isPresented: $showList) { SendLaterList() }
        }
    }
}

/// The waiting messages: tap one to change its words or time, swipe or Cancel to remove it.
struct SendLaterList: View {
    @Environment(\.dismiss) private var dismiss
    @State private var queued = SendLater.all
    @State private var editing: LaterMessage?

    var body: some View {
        NavigationStack {
            List {
                ForEach(queued) { item in
                    Button { editing = item } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.text).lineLimit(2).foregroundStyle(.primary)
                            Text(item.at.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Cancel message", role: .destructive) { cancel(item) }
                    }
                    .accessibilityAction(named: "Cancel message") { cancel(item) }
                }
            }
            .overlay {
                if queued.isEmpty { ContentUnavailableView("Nothing scheduled", systemImage: "clock") }
            }
            .navigationTitle("Scheduled")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing) { item in
                SendLaterEdit(item: item) { changed in
                    SendLater.update(changed)
                    queued = SendLater.all
                    editing = nil
                } onCancelMessage: {
                    cancel(item)
                    editing = nil
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func cancel(_ item: LaterMessage) {
        SendLater.remove(item.id)
        queued = SendLater.all
    }
}

/// One scheduled message: its words and time, Save, or Cancel message.
struct SendLaterEdit: View {
    @Environment(\.dismiss) private var dismiss
    @State var item: LaterMessage
    let onSave: (LaterMessage) -> Void
    let onCancelMessage: () -> Void

    private var canSave: Bool { !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && item.at > Date() }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Message", text: $item.text, axis: .vertical).lineLimit(2...8)
                    DatePicker("Send at", selection: $item.at, in: Date()...)
                }
                Section {
                    Button("Cancel message", role: .destructive, action: onCancelMessage)
                }
            }
            .navigationTitle("Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        item.text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(item)
                    }
                    .disabled(!canSave)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// The small line above the composer while she reads a page, after scheduling, or when a + action failed.
struct PlusNoteLine: View {
    let model: PlusMenuModel
    let herName: String

    var body: some View {
        if model.reading {
            Label("\(herName) is reading the page…", systemImage: "link")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Theme.surfaceRaised, in: .capsule)
                .padding(.top, 2)
        } else if let failure = model.failure {
            HStack(alignment: .firstTextBaseline) {
                Text(failure).font(.footnote).foregroundStyle(.red)
                Spacer()
                Button("OK") { model.failure = nil }.font(.footnote.bold())
            }
            .padding(.horizontal)
        } else if let note = model.note {
            Label(note, systemImage: "checkmark")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Theme.surfaceRaised, in: .capsule)
                .padding(.top, 2)
        }
    }
}


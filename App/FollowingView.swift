import SwiftUI
import SwiftData
import HopeCore

/// Found > ⋯ > Following: the RedGIFs creators and tags, subreddits, Reddit users and gallery pages
/// whose new clips and photos come into Found on their own. Add one by pasting a link or typing a name;
/// each has its own on/off switch and a daily maximum (and, for RedGIFs, Clips / Photos / Both); drag
/// to reorder (checked top to bottom), swipe to remove. Removing one keeps what's already in Found.
struct FollowingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var sources: [RedGifsFollow.Source] = FollowingStore.sources
    @State private var auto = FollowingStore.auto
    @State private var chargerOnly = FollowingStore.chargerOnly
    @State private var captionPhotos = FollowingStore.captionPhotos
    @State private var entry = ""
    @State private var plainKind: RedGifsFollow.Kind = .creator
    @State private var addError: String?
    private var sync: FollowingSync { FollowingSync.shared }

    var body: some View {
        NavigationStack {
            Form {
                addSection
                listSection
                checkSection
                settingsSection
            }
            .navigationTitle("Following")
            .task { CaptionListStore.shared.loadIfNeeded() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if !sources.isEmpty {
                    ToolbarItem(placement: .topBarLeading) { EditButton() }
                }
            }
            // The background pull reads the saved list, so a check writes its times back here.
            .onChange(of: sync.running) { _, running in
                if !running { sources = FollowingStore.sources }
            }
        }
    }

    // MARK: Add

    private var addSection: some View {
        Section {
            Picker("A name is a", selection: $plainKind) {
                ForEach(RedGifsFollow.Kind.typed, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
            HStack {
                TextField(placeholder, text: $entry)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(add)
                PasteButton(payloadType: String.self) { strings in
                    Task { @MainActor in
                        entry = strings.first ?? ""
                        add()
                    }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
            }
            Button("Follow", systemImage: "plus.circle.fill", action: add)
                .disabled(entry.trimmingCharacters(in: .whitespaces).isEmpty)
            if let addError {
                Text(addError).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Add")
        } footer: {
            Text("Paste a RedGIFs, Reddit or gallery page link, or type a name: @name for a RedGIFs creator, #tag for a RedGIFs tag, r/name for a subreddit, u/name for a Reddit user. Reddit and gallery pages bring in photos only.")
        }
    }

    private var placeholder: String {
        switch plainKind {
        case .creator: "Creator name or link"
        case .tag: "Tag or tag link"
        case .subreddit: "Subreddit name or link"
        case .redditUser: "Reddit user name or link"
        case .page: "Gallery page link"
        }
    }

    private func add() {
        guard let parsed = RedGifsFollow.parse(entry, plain: plainKind) else {
            addError = "That isn't a name or link Hope can follow."
            return
        }
        let new = RedGifsFollow.Source(kind: parsed.kind, name: parsed.name)
        guard !sources.contains(where: { $0.sameAs(new) }) else {
            addError = "Already following \(new.label)."
            return
        }
        sources.append(new)
        save()
        entry = ""
        addError = nil
    }

    // MARK: The list

    private var listSection: some View {
        Section {
            if sources.isEmpty {
                Text("Not following anyone yet.").foregroundStyle(.secondary)
            }
            ForEach($sources) { $source in
                SourceRow(source: $source) { save() }
            }
            .onDelete { offsets in
                sources.remove(atOffsets: offsets)
                save()
            }
            .onMove { from, to in
                sources.move(fromOffsets: from, toOffset: to)
                save()
            }
        } header: {
            Text("Following")
        } footer: {
            if !sources.isEmpty {
                Text("Checked top to bottom. Removing one keeps what's already in Found.")
            }
        }
    }

    // MARK: Check now and the switches

    private var checkSection: some View {
        Section {
            Button {
                save()
                sync.checkNow(context: context)
            } label: {
                HStack {
                    Label("Check now", systemImage: "arrow.clockwise")
                    Spacer()
                    if sync.running { ProgressView() }
                }
            }
            .disabled(sync.running || !sources.contains(where: \.isOn))
            if let status = sync.status {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
            if let last = FollowingStore.lastRun {
                LabeledContent("Last checked", value: last.formatted(.relative(presentation: .named)))
                    .font(.footnote)
            }
        }
    }

    private var settingsSection: some View {
        Section {
            Toggle("Check on their own", isOn: $auto)
                .onChange(of: auto) { FollowingStore.auto = auto; sync.schedule() }
            Toggle("In the background only while charging", isOn: $chargerOnly)
                .onChange(of: chargerOnly) { FollowingStore.chargerOnly = chargerOnly; sync.schedule() }
                .disabled(!auto)
            Toggle("Caption new photos from my list", isOn: $captionPhotos)
                .onChange(of: captionPhotos) { FollowingStore.captionPhotos = captionPhotos }
        } footer: {
            Text("When on, Hope checks when you open it (every few hours at most) and when iOS gives it background time. It skips a warm phone and Low Power Mode. New clips arrive muted and photos as they are, marked with where they came from, up to each one's daily limit. " + captionNote)
        }
    }

    /// How many unused captions are left for new photos.
    private var captionNote: String {
        guard captionPhotos else { return "" }
        let store = CaptionListStore.shared
        switch store.ready.count {
        case 0: return "Your caption list has no unused captions, so photos come in without one. Import a list in the caption editor's \"Pick from my list\"."
        case 1: return "Each new photo gets the next unused caption from your list: 1 left."
        default: return "Each new photo gets the next unused caption from your list: \(store.ready.count) left."
        }
    }

    private func save() {
        FollowingStore.sources = sources
        sync.schedule()
    }
}

private struct SourceRow: View {
    @Binding var source: RedGifsFollow.Source
    let onChange: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $source.isOn) {
                Label(source.label, systemImage: icon)
            }
            .onChange(of: source.isOn) { onChange() }
            if source.kind.isRedGifs {
                Picker("Brings in", selection: $source.media) {
                    ForEach(RedGifsFollow.Media.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: source.media) { onChange() }
                .disabled(!source.isOn)
            }
            Stepper(value: $source.maxPerDay, in: RedGifsFollow.perDayRange) {
                Text("Up to \(source.maxPerDay) a day").font(.subheadline)
            }
            .onChange(of: source.maxPerDay) { onChange() }
            .disabled(!source.isOn)
            if let error = source.lastError {
                Text(error).font(.caption).foregroundStyle(.orange)
            } else if let checked = source.lastCheckedAt {
                Text("Checked \(checked.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var icon: String {
        switch source.kind {
        case .creator, .redditUser: "person.crop.circle"
        case .tag: "number"
        case .subreddit: "bubble.left.and.bubble.right"
        case .page: "photo.on.rectangle"
        }
    }
}

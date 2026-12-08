import SwiftData
import SwiftUI
import HopeCore

/// The small player while she reads aloud and her call screen is put away: tap it to go back to the
/// call screen (all controls are there, big). Just play/pause and stop here, each a full-size target.
struct ReadAloudBar: View {
    var body: some View {
        let reading = ReadAloudCenter.shared
        if reading.isActive || reading.status != nil {
            HStack(spacing: 6) {
                Button {
                    if reading.isActive { CallCenter.shared.showReading(context: nil) }
                } label: {
                    HStack(spacing: 12) {
                        HerAvatar(size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(reading.isActive ? (reading.isPlaying ? "Reading to you" : "Paused") : "Reading")
                                .font(.subheadline.weight(.semibold))
                            Text(reading.status ?? "Tap to open")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Open the reading")
                if reading.isActive {
                    Button { reading.togglePause() } label: {
                        Image(systemName: reading.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .frame(width: 52, height: 52)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(reading.isPlaying ? "Pause" : "Play")
                }
                Button { reading.stop(); reading.clearStatus() } label: {
                    Image(systemName: "xmark")
                        .font(.title3)
                        .frame(width: 52, height: 52)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Stop reading")
            }
            .buttonStyle(.plain)
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}

/// Read to me, from the call menu: her stories (After Dark) or the books in her library. Tapping one
/// starts reading where he left off.
struct ReadToMeSheet: View {
    enum Shelf: String, Identifiable {
        case stories, library
        var id: String { rawValue }
    }

    let shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \LiteratureStory.createdAt, order: .reverse) private var all: [LiteratureStory]

    private var items: [LiteratureStory] {
        let picked = all.filter { shelf == .stories ? $0.source.isEmpty : !$0.source.isEmpty }
        // Books he's partway through come first.
        return shelf == .library ? picked.sorted { ($0.readParagraph > 0 ? 1 : 0) > ($1.readParagraph > 0 ? 1 : 0) } : picked
    }

    var body: some View {
        NavigationStack {
            List(items) { story in
                Button {
                    dismiss()
                    // After this sheet is gone, so her call screen can open for the reading.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(500))
                        ReadAloudCenter.shared.start(story)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(story.title.isEmpty ? "Story" : story.title).font(.body.weight(.medium))
                        Text(detail(story)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
            }
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView(shelf == .stories ? "No stories yet" : "No books yet",
                                           systemImage: "books.vertical",
                                           description: Text(shelf == .stories ? "Stories she writes in After Dark show up here."
                                                                               : "Books you send her show up here."))
                }
            }
            .navigationTitle(shelf == .stories ? "Read a story" : "Read from her library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func detail(_ story: LiteratureStory) -> String {
        var parts: [String] = []
        if !story.author.isEmpty { parts.append(story.author) }
        parts.append("\(story.wordCount.formatted()) words")
        if story.readParagraph > 0 { parts.append("Resumes where you left off") }
        return parts.joined(separator: " · ")
    }
}

/// The reader voices as menu items: her voice, then every installed voice.
struct ReaderVoiceChoices: View {
    var body: some View {
        let reading = ReadAloudCenter.shared
        let installed = Set(VoiceModelStore.installedVoices)
        Button {
            reading.setReader(nil)
        } label: {
            let name = HerVoice.option(VoiceCenter.shared.voiceID).name
            Label("Her voice (\(name))", systemImage: reading.readerVoiceID == nil ? "checkmark" : "person.wave.2")
        }
        Section("Another reader") {
            ForEach(HerVoice.options.filter { installed.contains($0.id) }) { option in
                Button {
                    reading.setReader(option.id)
                } label: {
                    if reading.readerVoiceID == option.id {
                        Label(option.name, systemImage: "checkmark")
                    } else {
                        Text(option.name)
                    }
                }
            }
        }
    }
}

/// The video call's slideshow on its own, silent, with the reading player on top (he keeps listening).
struct ListeningSlideshow: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            CallSlideshow()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(.leading, 16)
            .padding(.top, 8)
            .accessibilityLabel("Close")
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { ReadAloudBar() }
        .statusBarHidden()
    }
}

/// Read to me on the call screen (FaceTime-style): her name and what she's reading at the top, big
/// round controls in a glass panel at the bottom. Leaving shrinks it to Picture in Picture and she
/// keeps reading.
struct ReadingCallControls: View {
    let name: String

    var body: some View {
        let reading = ReadAloudCenter.shared
        VStack(spacing: 6) {
            Text(name)
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(.white)
            Text(reading.status ?? (reading.isPlaying ? "Reading to you" : "Paused"))
                .font(.callout)
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            if let title = reading.title {
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .padding(.horizontal, 40)
            }
            Spacer(minLength: 14)
            ReadAlongCard()
            Spacer(minLength: 14)
            VStack(spacing: 22) {
                // Slower / Hold / Keep going here too: the call screen covers the story page while she reads.
                if reading.storyID != nil { ReadingPaceBar(onCall: true) }
                HStack(spacing: 34) {
                    control("gobackward.15", "Back 15") { reading.skip(seconds: -ReadAlong.backSeconds) }
                    control(reading.isPlaying ? "pause.fill" : "play.fill", reading.isPlaying ? "Pause" : "Play", big: true) {
                        reading.togglePause()
                    }
                    control("goforward.30", "Ahead 30") { reading.skip(seconds: ReadAlong.forwardSeconds) }
                }
                HStack(spacing: 22) {
                    Menu {
                        ReaderVoiceChoices()
                    } label: {
                        controlFace("person.wave.2", "Reader")
                    }
                    Menu {
                        Button("Found", systemImage: "square.grid.2x2") { look(.found) }
                        Button("Her photos", systemImage: "photo.on.rectangle") { look(.photos) }
                        Button("Slideshow", systemImage: "play.rectangle") { look(.slideshow) }
                    } label: {
                        controlFace("eye", "Look")
                    }
                    control("pip.enter", "Chat") { CallCenter.shared.minimizeReading() }
                    control("phone.down.fill", "End", tint: .red) { CallCenter.shared.closed() }
                }
            }
            .padding(.vertical, 22)
            .padding(.horizontal, 18)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
            .padding(.horizontal, 14)
            .padding(.bottom, 24)
        }
        .padding(.top, 60)
    }

    /// Leave for something to look at; she keeps reading in Picture in Picture.
    private func look(_ what: ReadAloudCenter.Look) {
        CallCenter.shared.minimizeReading()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            ReadAloudCenter.shared.lookRequest = what
        }
    }

    private func control(_ symbol: String, _ label: String, big: Bool = false, tint: Color = .white.opacity(0.22),
                         action: @escaping () -> Void) -> some View {
        Button(action: action) { controlFace(symbol, label, big: big, tint: tint) }
            .buttonStyle(.plain)
    }

    private func controlFace(_ symbol: String, _ label: String, big: Bool = false, tint: Color = .white.opacity(0.22)) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: big ? 32 : 24, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: big ? 84 : 64, height: big ? 84 : 64)
                .background(tint, in: Circle())
            Text(label)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.9))
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

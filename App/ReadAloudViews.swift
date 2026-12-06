import SwiftData
import SwiftUI
import HopeCore

/// The small player while she reads aloud: title, what's happening, back, play/pause, next, stop.
/// Shown in the chat and in the reader; the lock screen has the same controls.
struct ReadAloudBar: View {
    var body: some View {
        let reading = ReadAloudCenter.shared
        if reading.isActive || reading.status != nil {
            HStack(spacing: 14) {
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative, isActive: reading.isPlaying)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(reading.title ?? "Reading aloud")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let status = reading.status {
                        Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                if reading.isActive {
                    // Keep listening while looking at something else.
                    Menu {
                        Button("Found", systemImage: "square.grid.2x2") { reading.lookRequest = .found }
                        Button("Her photos", systemImage: "photo.on.rectangle") { reading.lookRequest = .photos }
                        Button("Slideshow", systemImage: "play.rectangle") { reading.lookRequest = .slideshow }
                    } label: { Image(systemName: "eye") }
                        .accessibilityLabel("Look at something while she reads")
                    ReaderVoiceMenu()
                    Button { reading.skip(-1) } label: { Image(systemName: "backward.fill") }
                        .accessibilityLabel("Back a paragraph")
                    Button { reading.togglePause() } label: {
                        Image(systemName: reading.isPlaying ? "pause.fill" : "play.fill").font(.title3)
                    }
                    .accessibilityLabel(reading.isPlaying ? "Pause" : "Play")
                    Button { reading.skip(1) } label: { Image(systemName: "forward.fill") }
                        .accessibilityLabel("Next paragraph")
                }
                Button { reading.stop(); reading.clearStatus() } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Stop reading")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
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
                    ReadAloudCenter.shared.start(story)
                    dismiss()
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

/// Pick who reads (her voice, or another of the voices), from the player. The reading goes on from
/// where it is in the new voice. Her own voice in Settings stays as it is.
struct ReaderVoiceMenu: View {
    var body: some View {
        let reading = ReadAloudCenter.shared
        let installed = Set(VoiceModelStore.installedVoices)
        Menu {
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
        } label: {
            Image(systemName: "person.wave.2")
        }
        .accessibilityLabel("Reader voice")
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

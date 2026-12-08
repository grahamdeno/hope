import SwiftUI
import HopeCore

/// "Prepare audio" for one book or story (the shelf's long-press menu, the book page and the reader's
/// menu): queues it to be made on the charger, or makes it now.
struct PrepareAudioMenu: View {
    let story: LiteratureStory

    var body: some View {
        let prep = AudioPrep.shared
        switch prep.state(story) {
        case .none:
            Button("Prepare audio tonight", systemImage: "moon.zzz") { prep.prepare(story) }
            Button("Prepare audio now", systemImage: "waveform.badge.plus") { prep.prepare(story, now: true) }
        case .queued, .partly:
            Button("Prepare audio now", systemImage: "waveform.badge.plus") { prep.prepare(story, now: true) }
            Button("Remove prepared audio", systemImage: "trash", role: .destructive) { prep.remove(story) }
        case .making:
            Button("Stop preparing", systemImage: "stop.circle") { prep.stop() }
            Button("Remove prepared audio", systemImage: "trash", role: .destructive) { prep.remove(story) }
        case .ready:
            Button("Remove prepared audio", systemImage: "trash", role: .destructive) { prep.remove(story) }
        }
    }
}

/// One line saying how far her prepared reading of a story is.
struct PreparedAudioLine: View {
    let story: LiteratureStory

    var body: some View {
        let state = AudioPrep.shared.state(story)
        if let text = Self.text(state) {
            Label(text, systemImage: state == .ready ? "checkmark.circle" : "waveform")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    static func text(_ state: AudioPrep.State) -> String? {
        switch state {
        case .none: nil
        case .queued: "Audio will be prepared on the charger"
        case .making(let done, let total): "Preparing audio: \(done) of \(total) parts"
        case .partly(let done, let total): "Audio prepared: \(done) of \(total) parts"
        case .ready: "Audio prepared"
        }
    }
}

/// Settings > Her voice > Prepared audio: Chatterbox's download (until it's here), Prepare her whole
/// library, Prepare now, and his "Say it like" list.
struct PreparedAudioSettingsSection: View {
    var body: some View {
        let prep = AudioPrep.shared
        let store = ChatterboxStore.shared
        let herVoice = HerChatterboxVoice.shared
        Section {
            switch store.state {
            case .missing, .failed:
                LabeledContent("Chatterbox", value: store.statusText)
                Button("Download Chatterbox (about 1.3 GB)") { store.download() }
            case .working:
                LabeledContent("Chatterbox", value: store.statusText)
                Button("Cancel download", role: .destructive) { store.cancel() }
            case .ready:
                if store.needsVoiceFiles {
                    Button("Download voice files (about 172 MB)") { store.download() }
                } else if !ChatterboxVoices.herIsMade {
                    if herVoice.busy {
                        Text(herVoice.status ?? "Learning her voice…").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        if let status = herVoice.status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                        Button("Try again: learn her voice") { herVoice.make() }
                            .disabled(!VoiceModelStore.isInstalled)
                    }
                }
            }
            if prep.isRunning {
                Button("Stop preparing", role: .destructive) { prep.stop() }
            } else if prep.hasWork {
                Button("Prepare now") { prep.runNow() }
            }
            if let note = prep.note {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Prepared audio")
        } footer: {
            Text("Made on the charger so later it plays without heating the phone.")
        }
    }
}

/// Her voice > Advanced: his "Say it like" list for words she says wrong.
struct SayItLikeSection: View {
    @State private var sayLike: [ReadingScript.SayLike] = PreparedAudio.sayLike

    var body: some View {
        Section {
            ForEach($sayLike) { $entry in
                HStack {
                    TextField("Word", text: $entry.word)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    TextField("Say it like", text: $entry.say)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .onDelete { sayLike.remove(atOffsets: $0) }
            Button("Add a word", systemImage: "plus") { sayLike.append(ReadingScript.SayLike(word: "", say: "")) }
        } header: {
            Text("Say it like")
        } footer: {
            Text("For words she says wrong: the word, then how it sounds.")
        }
        .onChange(of: sayLike) {
            let kept = sayLike.filter { !$0.word.trimmingCharacters(in: .whitespaces).isEmpty }
            if let data = try? JSONEncoder().encode(kept) { UserDefaults.standard.set(data, forKey: "readingSayLike") }
        }
    }
}

/// Settings > Her voice > Advanced: emphasis, Chatterbox's speed so far, storage limit, and the delete
/// and remove buttons.
struct PreparedAudioAdvancedSections: View {
    @State private var total: Int64 = 0
    @State private var confirmDelete = false
    @AppStorage(ChatterboxVoice.emphasisKey) private var emphasis: Double = Double(ChatterboxVoice.defaultEmphasis)

    var body: some View {
        let prep = AudioPrep.shared
        let store = ChatterboxStore.shared
        Section {
            Toggle("Prepare her whole library", isOn: Binding(get: { prep.wholeLibrary }, set: { prep.wholeLibrary = $0 }))
        } footer: {
            Text("On by default: her books are read ahead on the charger.")
        }
        Section {
            VStack(alignment: .leading) {
                Text("Emphasis \(String(format: "%.2f", emphasis))")
                Slider(value: $emphasis, in: Double(ChatterboxVoice.emphasisRange.lowerBound)...Double(ChatterboxVoice.emphasisRange.upperBound), step: 0.05)
            }
            if let summary = ChatterboxStats.summary { Text(summary).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Chatterbox")
        } footer: {
            Text("Default 0.50. Changing it makes her library's audio again.")
        }
        .onChange(of: emphasis) { prep.planLibrary() }

        Section {
            Picker("Storage limit", selection: Binding(get: { prep.capBytes }, set: { prep.capBytes = $0 })) {
                ForEach(AudioPrepPlan.caps, id: \.self) { Text(AudioPrepPlan.capLabel($0)).tag($0) }
            }
            LabeledContent("Saved", value: ByteCountFormatter.string(fromByteCount: total, countStyle: .file))
            LabeledContent("Waiting", value: "\(prep.queue.count)")
        } header: {
            Text("Storage")
        } footer: {
            Text("Past the limit, the least recently played goes first.")
        }
        .onAppear { total = PreparedAudio.totalBytes() }
        .onChange(of: prep.revision) { total = PreparedAudio.totalBytes() }

        Section {
            Button("Delete all prepared audio", role: .destructive) { confirmDelete = true }
                .disabled(total == 0 && prep.queue.isEmpty)
            if store.state == .ready {
                Button("Remove Chatterbox", role: .destructive) { store.remove() }
            }
        }
        .confirmationDialog("Delete all prepared audio?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) {
                prep.removeAll()
                total = 0
            }
        }
    }
}

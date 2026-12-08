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

/// Settings > Her voice > Prepared audio: what's saved, Delete all, and his "Say it like" list.
struct PreparedAudioSettingsSection: View {
    @State private var total: Int64 = 0
    @State private var confirmDelete = false
    @State private var sayLike: [ReadingScript.SayLike] = PreparedAudio.sayLike

    @AppStorage(ChatterboxVoice.engineKey) private var useChatterbox = false
    @AppStorage(ChatterboxVoice.emphasisKey) private var emphasis: Double = Double(ChatterboxVoice.defaultEmphasis)
    @AppStorage(ChatterboxVoices.choiceKey) private var chatterboxVoice = "her"

    var body: some View {
        let prep = AudioPrep.shared
        let store = ChatterboxStore.shared
        let sample = ChatterboxSample.shared
        let herVoice = HerChatterboxVoice.shared
        Section {
            Picker("Reading engine", selection: $useChatterbox) {
                Text("Kokoro").tag(false)
                Text("Chatterbox (trial)").tag(true)
            }
            .disabled(!ChatterboxStore.isInstalled && !useChatterbox)
            LabeledContent("Chatterbox", value: store.statusText)
            switch store.state {
            case .missing, .failed:
                Button("Download Chatterbox (about 1.3 GB)") { store.download() }
            case .working:
                Button("Cancel download", role: .destructive) { store.cancel() }
            case .ready:
                if store.needsVoiceFiles {
                    Button("Download voice files (about 172 MB)") { store.download() }
                }
                Picker("Voice", selection: $chatterboxVoice) {
                    Text(ChatterboxVoices.herIsMade ? "Her voice (her reader voice)" : "Her voice (make it below)").tag("her")
                    ForEach(VoiceModelStore.installedVoices.filter { FileManager.default.fileExists(atPath: ChatterboxVoices.herURL($0).path) }, id: \.self) { id in
                        Text("From Kokoro: \(HerVoice.option(id).name)").tag("k:\(id)")
                    }
                    ForEach(ChatterboxVoices.presets.filter(\.isPresent), id: \.id) { preset in
                        Text("Chatterbox: \(preset.name)").tag(preset.id)
                    }
                }
                Button(ChatterboxVoices.herIsMade ? "Make her voice again from Kokoro" : "Make her voice from Kokoro") { herVoice.make() }
                    .disabled(herVoice.busy || store.needsVoiceFiles || !VoiceModelStore.isInstalled)
                Button("Learn all her Kokoro voices") { herVoice.makeAll() }
                    .disabled(herVoice.busy || store.needsVoiceFiles || !VoiceModelStore.isInstalled)
                if let status = herVoice.status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                VStack(alignment: .leading) {
                    Text("Emphasis \(String(format: "%.2f", emphasis))")
                    Slider(value: $emphasis, in: Double(ChatterboxVoice.emphasisRange.lowerBound)...Double(ChatterboxVoice.emphasisRange.upperBound), step: 0.05)
                }
                Button("Play a sample: Chatterbox") { sample.play(chatterbox: true) }.disabled(sample.busy)
                Button("Play a sample: Kokoro") { sample.play(chatterbox: false) }.disabled(sample.busy || !VoiceModelStore.isInstalled)
                if let status = sample.status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                if let summary = ChatterboxStats.summary { Text(summary).font(.footnote).foregroundStyle(.secondary) }
                Button("Remove Chatterbox", role: .destructive) { store.remove() }
            }
        } header: {
            Text("Reading engine")
        } footer: {
            Text("Chatterbox is a more natural voice for prepared audio, on trial. Her voice is learned on the phone from a short clip of her Kokoro reader voice. It runs on the Neural Engine, never the GPU, and only makes prepared audio; live reading stays Kokoro. Emphasis sets how expressive it is (default 0.50); exclamations and quoted speech get a little more. Switching engine or emphasis makes her library's audio again.")
        }
        .onChange(of: useChatterbox) { prep.planLibrary() }
        .onChange(of: emphasis) { prep.planLibrary() }
        .onChange(of: chatterboxVoice) { prep.planLibrary() }

        Section {
            Toggle("Prepare her whole library", isOn: Binding(get: { prep.wholeLibrary }, set: { prep.wholeLibrary = $0 }))
            Picker("Storage limit", selection: Binding(get: { prep.capBytes }, set: { prep.capBytes = $0 })) {
                ForEach(AudioPrepPlan.caps, id: \.self) { Text(AudioPrepPlan.capLabel($0)).tag($0) }
            }
            LabeledContent("Saved", value: ByteCountFormatter.string(fromByteCount: total, countStyle: .file))
            LabeledContent("Waiting", value: "\(prep.queue.count)")
            if prep.isRunning {
                Button("Stop preparing", role: .destructive) { prep.stop() }
            } else if prep.hasWork {
                Button("Prepare now") { prep.runNow() }
            }
            if let note = prep.note {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            Button("Delete all prepared audio", role: .destructive) { confirmDelete = true }
                .disabled(total == 0 && prep.queue.isEmpty)
        } header: {
            Text("Prepared audio")
        } footer: {
            Text("Made while the phone charges, with the screen off or in Night mode, so later it plays without heating the phone: books you're in the middle of first, then the newest, until the limit. Past the limit, the least recently played goes first. About 18 MB an hour. Parts not made yet are read live. Long-press a book and pick Prepare audio now to move it to the front.")
        }
        .onAppear { total = PreparedAudio.totalBytes() }
        .onChange(of: prep.revision) { total = PreparedAudio.totalBytes() }
        .confirmationDialog("Delete all prepared audio?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) {
                prep.removeAll()
                total = 0
            }
        }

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
            Text("For names or words she says wrong: type the word, then how it sounds (for example, spelled the way it's said). Used when she reads a book or story aloud.")
        }
        .onChange(of: sayLike) {
            let kept = sayLike.filter { !$0.word.trimmingCharacters(in: .whitespaces).isEmpty }
            if let data = try? JSONEncoder().encode(kept) { UserDefaults.standard.set(data, forKey: "readingSayLike") }
        }
    }
}

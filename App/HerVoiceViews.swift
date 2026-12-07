import SwiftUI
import HopeCore

/// Settings > Her voice (and the voice guide's Pick step): download, the voice list with a sample
/// for each, Read her replies aloud, and speed.
struct HerVoiceSettingsView: View {
    @State private var confirmRemove = false

    var body: some View {
        let store = VoiceModelStore.shared
        let voice = VoiceCenter.shared
        Form {
            Section {
                LabeledContent("Status", value: store.statusText)
                switch store.state {
                case .missing, .failed:
                    Button(store.state == .missing ? "Download her voice" : "Try again") { store.download() }
                case .working, .checking:
                    Button("Stop", role: .destructive) { store.cancel() }
                case .ready:
                    EmptyView()
                }
            } footer: {
                Text("Kokoro, an open voice model, runs entirely on this phone. Its voices are synthetic, not copies of anyone. Speech is made only after she finishes writing, never while a photo is drawing, and never on a very hot phone.")
            }

            if store.state == .ready {
                Section {
                    ForEach(HerVoice.available(in: VoiceModelStore.installedVoices)) { option in
                        VoiceOptionRow(option: option, chosen: voice.voiceChosen && voice.voiceID == option.id) {
                            voice.voiceID = option.id
                            voice.voiceChosen = true
                        }
                    }
                } header: {
                    Text("Her voice")
                } footer: {
                    Text("Tap the play button to hear a voice, then tap its name to pick it.")
                }

                Section {
                    Toggle("Read her replies aloud", isOn: Binding(get: { voice.readAloud }, set: { voice.readAloud = $0 }))
                    Picker("Speed", selection: Binding(get: { voice.speed }, set: { voice.speed = $0 })) {
                        ForEach(HerVoice.speeds, id: \.self) { speed in
                            Text(speed == 1 ? "Normal" : String(format: "%.1f×", speed)).tag(speed)
                        }
                    }
                } footer: {
                    Text("Off by default. When on, each new reply is read once it's finished, only while Hope is open and the phone isn't hot. The speaker under any of her messages works either way.")
                }

                if let note = voice.note {
                    Section { Text(note).font(.footnote).foregroundStyle(.secondary) }
                }

                PreparedAudioSettingsSection()

                Section {
                    Button("Remove her voice", role: .destructive) { confirmRemove = true }
                }
            }
        }
        .navigationTitle("Her voice")
        .onAppear { store.refresh() }
        .onDisappear {
            if case .speaking(let key) = voice.phase, key.hasPrefix("sample-") { voice.stop() }
        }
        .confirmationDialog("Remove her voice?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { store.remove() }
        } message: {
            Text("Her messages stay as they are. Hearing her again means downloading the voice again.")
        }
    }
}

private struct VoiceOptionRow: View {
    let option: HerVoice.Option
    let chosen: Bool
    let pick: () -> Void

    var body: some View {
        let voice = VoiceCenter.shared
        let state = voice.state(for: VoiceCenter.sampleKey(option.id))
        HStack(spacing: 12) {
            Button(action: pick) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.name).foregroundStyle(.primary)
                    Text(option.note).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if chosen {
                Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityLabel("Chosen")
            }
            Button {
                voice.playSample(option.id)
            } label: {
                SpeakerGlyph(state: state, idle: "play.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(state == .idle ? "Play a sample of \(option.name)" : "Stop the sample")
        }
        .accessibilityElement(children: .contain)
    }
}

/// Idle, waiting (a clock), preparing (a spinner) or speaking (stop).
struct SpeakerGlyph: View {
    let state: VoiceCenter.Phase
    var idle = "speaker.wave.2.fill"

    var body: some View {
        switch state {
        case .idle: Image(systemName: idle)
        case .waiting: Image(systemName: "clock")
        case .preparing: ProgressView().controlSize(.small)
        case .speaking: Image(systemName: "stop.circle.fill")
        }
    }
}

/// The small speaker under one of her messages, once her voice is downloaded.
struct SpeakButton: View {
    let message: ChatMessage
    @Environment(ChatController.self) private var chat

    var body: some View {
        let voice = VoiceCenter.shared
        let state = voice.state(for: VoiceCenter.key(message))
        if voice.isInstalled, !HerVoice.spokenText(ImagePrompt.extractMarker(message.text).text).isEmpty {
            Button {
                voice.toggle(message) { [weak chat] in chat?.isBusy ?? false }
            } label: {
                SpeakerGlyph(state: state)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 22, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.leading, 6)
            .accessibilityLabel(Self.label(state))
        }
    }

    private static func label(_ state: VoiceCenter.Phase) -> String {
        switch state {
        case .idle: "Hear this message"
        case .waiting: "Waiting for her to finish, then this message is read. Tap to cancel."
        case .preparing: "Getting her voice ready. Tap to cancel."
        case .speaking: "Stop reading"
        }
    }
}

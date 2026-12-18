import SwiftUI
import HopeCore

/// Settings > Her voice: download, Read her replies aloud, speed, prepared audio and his Say it like list.
/// Her voice is Nicole for good (his call, 2026-12-08), so there's nothing to pick; the rarely touched
/// settings and the remove buttons sit behind Advanced.
struct HerVoiceSettingsView: View {
    static func dot(_ state: VoiceModelStore.State) -> Color {
        switch state {
        case .ready: .green
        case .missing, .failed: .red
        case .working, .checking: .orange
        }
    }

    var body: some View {
        let store = VoiceModelStore.shared
        let voice = VoiceCenter.shared
        Form {
            Section {
                // A dot and her name up front, like Her mind (N16); the details stay one line below.
                StatusDotLabel(title: "Her voice", color: Self.dot(store.state))
                if store.state != .ready {
                    Text(store.statusText).font(.footnote).foregroundStyle(.secondary)
                }
                switch store.state {
                case .missing, .failed:
                    Button(store.state == .missing ? "Download her voice" : "Try again") { store.download() }
                case .working, .checking:
                    Button("Stop", role: .destructive) { store.cancel() }
                case .ready:
                    EmptyView()
                }
            } footer: {
                Text("Her voice runs entirely on this phone.")
            }

            if store.state == .ready {
                Section {
                    Toggle("Read her replies aloud", isOn: Binding(get: { voice.readAloud }, set: { voice.readAloud = $0 }))
                    Picker("Speed", selection: Binding(get: { voice.speed }, set: { voice.speed = $0 })) {
                        ForEach(HerVoice.speeds, id: \.self) { speed in
                            Text(speed == 1 ? "Normal" : String(format: "%.1f×", speed)).tag(speed)
                        }
                    }
                } footer: {
                    Text("The speaker under any of her messages works either way.")
                }

                if let note = voice.note {
                    Section { Text(note).font(.footnote).foregroundStyle(.secondary) }
                }

                PreparedAudioSettingsSection()

                Section {
                    NavigationLink("Advanced") { HerVoiceAdvancedView() }
                }
            }
        }
        .navigationTitle("Her voice")
        .onAppear { store.refresh() }
    }
}

/// Settings > Her voice > Advanced: emphasis, speed numbers, storage, and the remove buttons.
struct HerVoiceAdvancedView: View {
    @State private var confirmRemove = false

    var body: some View {
        let store = VoiceModelStore.shared
        Form {
            SayItLikeSection()
            PreparedAudioAdvancedSections()
            Section {
                Button("Remove her voice", role: .destructive) { confirmRemove = true }
                    .disabled(store.state != .ready)
            }
        }
        .navigationTitle("Advanced")
        .confirmationDialog("Remove her voice?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { store.remove() }
        } message: {
            Text("Her messages stay as they are. Hearing her again means downloading the voice again.")
        }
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

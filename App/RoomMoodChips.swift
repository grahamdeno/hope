import SwiftUI
import SwiftData
import HopeCore

/// One-tap room moods. A few plain ones are built in; the rest are chips he saves himself on the
/// phone (his own label and mood words), kept only in UserDefaults on this phone, never in the repo.
struct MoodChip: Codable, Hashable, Identifiable {
    var label: String
    var text: String
    var id: String { label + "|" + text }

    static let builtIn: [MoodChip] = [
        MoodChip(label: "Cozy", text: "cozy and relaxed"),
        MoodChip(label: "Playful", text: "playful and lighthearted"),
        MoodChip(label: "Romantic", text: "romantic and affectionate"),
        MoodChip(label: "Calm", text: "calm and quiet"),
        MoodChip(label: "Cheeky", text: "cheeky and full of banter"),
        MoodChip(label: "Flirty", text: "flirty and a little bold"),
        MoodChip(label: "Teasing", text: "teasing and mischievous"),
        MoodChip(label: "Tired", text: "tired and low-key"),
    ]

    private static let key = "roomMoodChips"

    static var saved: [MoodChip] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let chips = try? JSONDecoder().decode([MoodChip].self, from: data) else { return [] }
        return chips
    }

    static func save(_ chips: [MoodChip]) {
        if let data = try? JSONEncoder().encode(chips) { UserDefaults.standard.set(data, forKey: key) }
    }

    static var all: [MoodChip] { builtIn + saved }
}

/// The chips row under a room's Mood field: tap one to use its words, Save as chip keeps what he
/// typed as a new chip, long-press one of his own to delete it.
struct MoodChipsRow: View {
    @Binding var mood: String
    @State private var saved = MoodChip.saved
    @State private var naming = false
    @State private var newLabel = ""

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MoodChip.builtIn + saved) { chip in
                    let own = saved.contains(chip)
                    Button(chip.label) { mood = chip.text }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .tint(Rooms.cleanMood(mood) == chip.text ? Color.accentColor : Color.secondary)
                        .contextMenu {
                            if own {
                                Button("Delete chip", systemImage: "trash", role: .destructive) {
                                    saved.removeAll { $0 == chip }
                                    MoodChip.save(saved)
                                }
                            }
                        }
                }
                let typed = Rooms.cleanMood(mood)
                if !typed.isEmpty, !(MoodChip.builtIn + saved).contains(where: { $0.text == typed }) {
                    Button("Save as chip", systemImage: "plus") { newLabel = ""; naming = true }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
            }
            .padding(.vertical, 2)
        }
        .alert("Name this mood", isPresented: $naming) {
            TextField("Name", text: $newLabel)
            Button("Save") {
                let label = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty else { return }
                saved.append(MoodChip(label: String(label.prefix(24)), text: Rooms.cleanMood(mood)))
                MoodChip.save(saved)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The chip keeps the mood words you typed, on this phone only.")
        }
    }
}

/// From a long-press on the name pill: the current room's mood, with the chips.
struct RoomMoodSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(ChatController.self) private var chat
    let room: Room
    @State private var mood = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Mood", text: $mood, axis: .vertical)
                        .lineLimit(1...4)
                    MoodChipsRow(mood: $mood)
                } footer: {
                    Text("How she feels and talks while you're both in the \(room.name.lowercased()). It never changes her photos.")
                }
                if !mood.isEmpty {
                    Section {
                        Button("Clear mood", role: .destructive) { mood = "" }
                    }
                }
            }
            .navigationTitle("Mood")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        chat.setRoomMood(room, to: mood, context: context)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .onAppear { mood = room.mood }
        .presentationDetents([.medium])
    }
}

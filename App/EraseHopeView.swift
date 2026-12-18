import SwiftUI

/// Erase Hope (design review 2, N4). Replaces Memory's old "Clear everything", whose footer said only
/// "Her persona stays." while it deleted every photo. This page says exactly what goes and what stays,
/// offers a backup first, and erases only after he types ERASE. It calls the same
/// `ChatController.clearEverything`, so what is deleted is unchanged.
struct EraseHopeView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var confirm = false
    @FocusState private var fieldFocused: Bool

    static let word = "ERASE"

    private var armed: Bool {
        typed.trimmingCharacters(in: .whitespaces).uppercased() == Self.word
    }

    var body: some View {
        Form {
            Section {
                Label("Every message between you", systemImage: "bubble.left.and.bubble.right")
                Label("All her photos, GIFs and clips, and the photos you sent", systemImage: "photo.on.rectangle")
                Label("Found, captioned photos and comics", systemImage: "square.grid.2x2")
                Label("Her album and secret stash", systemImage: "lock.rectangle.stack")
                Label("Her look photos", systemImage: "person.crop.square")
                Label("What she remembers and your summary", systemImage: "brain")
                Label("Messages waiting to be sent", systemImage: "clock")
            } header: {
                Text("Erased")
            }

            Section {
                Label("Her persona and details", systemImage: "person.text.rectangle")
                Label("Your books and stories", systemImage: "books.vertical")
                Label("Her models and voice", systemImage: "cpu")
                Label("Your settings", systemImage: "gearshape")
            } header: {
                Text("Kept")
            }

            Section {
                NavigationLink("Back up first") { BackupView() }
            } footer: {
                Text("A backup is the only way to get any of this back.")
            }

            Section {
                TextField("Type \(Self.word)", text: $typed)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($fieldFocused)
                    .submitLabel(.done)
                Button("Erase Hope", role: .destructive) {
                    fieldFocused = false
                    confirm = true
                }
                .disabled(!armed)
            } footer: {
                Text("Type \(Self.word) to turn on the button.")
            }
        }
        .navigationTitle("Erase Hope")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Erase Hope now?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Erase", role: .destructive) {
                chat.clearEverything(context: context)
                typed = ""
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your chats and every photo are deleted. This can't be undone.")
        }
    }
}

import SwiftUI
import SwiftData
import HopeCore

/// The card under her message when she offers a reminder or calendar event. Nothing is saved until he
/// taps Add; Not now dismisses it. The outcome stays on the card.
struct PhoneActionCard: View {
    let message: ChatMessage
    @Environment(\.modelContext) private var context
    @State private var error: String?

    var body: some View {
        if let action = message.phoneAction {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title).font(.subheadline.weight(.semibold))
                        Text((action.kind == .reminder ? "Reminder · " : "Calendar · ") + action.whenText())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: action.kind == .reminder ? "checklist" : "calendar")
                }
                switch action.status {
                case .proposed, .failed:
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                    HStack {
                        Button(action.kind == .reminder ? "Add reminder" : "Add to calendar") { add(action) }
                            .buttonStyle(.borderedProminent).tint(Theme.accent)
                        Button("Not now") { set(.declined) }
                            .buttonStyle(.bordered)
                    }
                    .font(.footnote)
                case .added:
                    Label("Added", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                case .declined:
                    Text("Not added").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .frame(maxWidth: 300, alignment: .leading)
        }
    }

    private func add(_ action: PhoneAction) {
        do {
            try WorldContextCenter.shared.save(action)
            error = nil
            set(.added)
        } catch {
            self.error = error.localizedDescription
            set(.failed)
        }
    }

    private func set(_ status: PhoneAction.Status) {
        guard var action = message.phoneAction else { return }
        action.status = status
        message.phoneAction = action
        try? context.save()
    }
}

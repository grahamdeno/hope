import SwiftUI
import SwiftData

/// The first-launch interview. She asks, Graham answers in the chat, and the answers fill
/// the profile.
struct SetupView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    @Query(filter: #Predicate<ChatMessage> { $0.isSetup == true }, sort: \ChatMessage.createdAt)
    private var messages: [ChatMessage]
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(messages) { message in
                            MessageBubble(text: message.text, role: message.role)
                                .id(message.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: messages.count) {
                    if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            Composer(text: $draft, focused: $focused, isGenerating: false, onSend: {
                chat.answerSetup(draft, context: context, modelStore: modelStore, settings: settings)
                draft = ""
            }, onStop: {})
        }
        .onAppear {
            chat.startSetupIfNeeded(context: context)
            focused = true
        }
    }
}

struct Composer: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let isGenerating: Bool
    let onSend: () -> Void
    let onStop: () -> Void
    var onPhoto: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if let onPhoto, !isGenerating {
                Button(action: onPhoto) {
                    Image(systemName: "camera.fill").font(.system(size: 20))
                }
                .padding(.bottom, 6)
                .accessibilityLabel("Ask her for a photo")
            }
            TextField("Message", text: $text, axis: .vertical)
                .lineLimit(1...6)
                .focused(focused)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(white: 0.14), in: .rect(cornerRadius: 20))
            if isGenerating {
                Button(action: onStop) {
                    Image(systemName: "stop.circle.fill").font(.system(size: 32))
                }
                .accessibilityLabel("Stop")
            } else {
                Button(action: onSend) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send")
            }
        }
        .tint(.pink)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

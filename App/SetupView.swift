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

/// One entry in the composer's + menu.
struct ComposerAction: Identifiable {
    let title: String
    let systemImage: String
    let action: () -> Void
    var id: String { title }
}

struct Composer: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let isGenerating: Bool
    let onSend: () -> Void
    let onStop: () -> Void
    /// Set in the main chat, so he can attach a photo for her to see.
    var attach: AttachControls? = nil
    /// The main chat never locks the composer: what he sends while she's busy is queued.
    var allowsQueue = false
    /// The main chat's + menu: "Photo for her to see", then these. Empty shows the paperclip.
    var create: [ComposerAction] = []
    @State private var showTray = false
    @State private var askVision = false

    private var hasPhoto: Bool { attach?.pendingPhoto.wrappedValue != nil }
    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (hasPhoto && attach?.visionState == .ready)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let attach {
                if case .downloading(let fraction) = attach.visionState {
                    ProgressView(value: fraction) {
                        Text("Getting her ready to see photos… \(Int(fraction * 100))%").font(.footnote)
                    }
                    .padding(.horizontal)
                    .padding(.top, 6)
                } else if attach.visionState == .checking {
                    ProgressView("Checking the vision model…").font(.footnote).padding(.top, 6)
                } else if case .failed(let message) = attach.visionState {
                    Text(message).font(.footnote).foregroundStyle(.red).padding(.horizontal).padding(.top, 6)
                }
                if let data = attach.pendingPhoto.wrappedValue {
                    PendingPhotoView(data: data) { attach.pendingPhoto.wrappedValue = nil }
                } else if showTray && attach.visionState == .ready && (allowsQueue || !isGenerating) {
                    AttachTray(pendingPhoto: attach.pendingPhoto) { showTray = false }
                }
            }
            row
        }
        .confirmationDialog("Let her see your photos?", isPresented: $askVision, titleVisibility: .visible) {
            Button("Download (\(attach?.visionSizeText ?? ""), Wi-Fi)") { attach?.onNeedVision() }
        } message: {
            Text("This downloads a vision model once. After that, photos are looked at on this phone only and stay inside Hope.")
        }
    }

    private func attachTapped(_ attach: AttachControls) {
        switch attach.visionState {
        case .ready: showTray.toggle()
        case .missing, .failed: askVision = true
        case .downloading, .checking: break
        }
    }

    private func isDownloading(_ state: ModelStore.State) -> Bool {
        if case .downloading = state { return true }
        return false
    }

    private var row: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if !create.isEmpty {
                Menu {
                    if let attach, allowsQueue || !isGenerating {
                        Button("Photo for her to see", systemImage: "photo") { attachTapped(attach) }
                            .disabled(attach.visionState == .checking || isDownloading(attach.visionState))
                        Divider()
                    }
                    ForEach(create) { item in
                        Button(item.title, systemImage: item.systemImage, action: item.action)
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .background(Color(white: 0.14), in: Circle())
                }
                .padding(.bottom, 2)
                .accessibilityLabel("Add")
            } else if let attach, allowsQueue || !isGenerating {
                Button { attachTapped(attach) } label: {
                    Image(systemName: "paperclip").font(.system(size: 20))
                }
                .padding(.bottom, 6)
                .accessibilityLabel("Attach a photo")
            }
            TextField("Message", text: $text, axis: .vertical)
                .lineLimit(1...6)
                .focused(focused)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(white: 0.14), in: .rect(cornerRadius: 20))
            if isGenerating && !(allowsQueue && canSend) {
                Button(action: onStop) {
                    Image(systemName: "stop.circle.fill").font(.system(size: 32))
                }
                .accessibilityLabel("Stop")
            } else {
                Button(action: onSend) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                }
                .disabled(!canSend)
                .accessibilityLabel("Send")
            }
        }
        .tint(.pink)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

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
    var subtitle: String = ""
    let action: () -> Void
    var id: String { title }
}

/// The + by the text box: one sheet of large tiles for everything you can make or send, grouped
/// by what it makes. Picking one closes the sheet first, then starts it.
struct CreateSheet: View {
    let items: [ComposerAction]
    let onPick: (ComposerAction) -> Void
    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(items) { item in
                        Button { onPick(item) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Image(systemName: item.systemImage)
                                    .font(.title2)
                                    .foregroundStyle(.pink)
                                    .frame(height: 30)
                                Text(item.title).font(.headline).foregroundStyle(.primary)
                                if !item.subtitle.isEmpty {
                                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
                            .padding(14)
                            .background(Color(white: 0.14), in: .rect(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .navigationTitle("Create")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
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
    /// The mic inside the text box when it's empty: speech to text on this phone only.
    var allowsDictation = false
    private var dictation: Dictation { Dictation.shared }
    @State private var showTray = false
    @State private var showCreate = false
    @Environment(\.colorScheme) private var scheme

    /// The Create sheet's tiles: a photo for her to see first (when he can attach one now), then
    /// the things to make.
    private var createTiles: [ComposerAction] {
        var tiles: [ComposerAction] = []
        if let attach, allowsQueue || !isGenerating,
           attach.visionState != .checking, !isDownloading(attach.visionState) {
            tiles.append(ComposerAction(title: "Photo for her", systemImage: "photo", subtitle: "Show her one of yours") {
                attachTapped(attach)
            })
        }
        return tiles + create
    }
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
            if allowsDictation, let problem = dictation.problem {
                Text(problem).font(.footnote).foregroundStyle(.orange).padding(.horizontal).padding(.top, 6)
            }
            row
        }
        .onDisappear { dictation.stop() }
        .sheet(isPresented: $showCreate) {
            CreateSheet(items: createTiles) { item in
                showCreate = false
                // After the sheet has gone, so whatever it opens (another sheet or a page) can show.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { item.action() }
            }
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

    /// A 44-point round button, the size of the + (his request: big tap targets).
    private func roundButton(_ symbol: String, fill: Color, tint: Color, size: CGFloat = 19) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 44, height: 44)
            .background(fill, in: Circle())
    }

    /// Right of the text box: Stop while she's busy (and nothing new to queue), Send once there's
    /// text, otherwise the mic (on-device dictation).
    @ViewBuilder
    private var trailingButton: some View {
        if isGenerating && !(allowsQueue && canSend) {
            Button(action: onStop) {
                roundButton("stop.fill", fill: Color(.tertiarySystemFill), tint: .primary, size: 16)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop")
        } else if canSend || !allowsDictation {
            Button {
                dictation.stop()
                onSend()
            } label: {
                roundButton("arrow.up", fill: canSend ? ChatColors.outgoing(scheme) : Color(.tertiarySystemFill),
                            tint: canSend ? .white : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("Send")
        } else {
            Button {
                if dictation.isListening {
                    dictation.stop()
                } else {
                    dictation.start(prefix: text) { heard in text = heard }
                }
            } label: {
                roundButton(dictation.isListening ? "waveform" : "mic",
                            fill: dictation.isListening ? ChatColors.outgoing(scheme) : Color(.tertiarySystemFill),
                            tint: dictation.isListening ? .white : .primary)
                    .symbolEffect(.pulse, isActive: dictation.isListening)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(dictation.isListening ? "Stop dictation" : "Dictate")
        }
    }

    private var row: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if !create.isEmpty {
                Button { showCreate = true } label: {
                    roundButton("plus", fill: Color(.tertiarySystemFill), tint: .primary, size: 20)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add")
            } else if let attach, allowsQueue || !isGenerating {
                Button { attachTapped(attach) } label: {
                    roundButton("paperclip", fill: Color(.tertiarySystemFill), tint: .primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Attach a photo")
            }
            // One line that grows as he types (up to six), Messages-style.
            TextField("Message", text: $text, axis: .vertical)
                .font(.body)
                .lineLimit(1...6)
                .focused(focused)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(minHeight: 44)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color(.separator), lineWidth: 0.5))
            trailingButton
        }
        .tint(ChatColors.outgoing(scheme))
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

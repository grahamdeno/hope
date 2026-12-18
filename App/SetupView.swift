import SwiftUI
import SwiftData
import PhotosUI
import UIKit
import HopeCore

/// The first-launch interview. She asks, Graham answers in the chat, and the answers fill
/// the profile.
struct SetupView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    @Query(filter: #Predicate<ChatMessage> { $0.isSetup == true }, sort: \ChatMessage.createdAt)
    private var messages: [ChatMessage]
    @Query private var relationships: [Relationship]
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var answered: Int { relationships.first?.setupAnswered ?? 0 }
    private var step: SetupInterview.Step? { SetupInterview.nextStep(after: answered) }

    var body: some View {
        VStack(spacing: 0) {
            // Her mind is still downloading (N10): one slim line on top, never a blocker for the questions.
            if modelStore.state != .ready {
                SetupDownloadBar()
            }
            if let label = SetupInterview.progressLabel(answered: answered) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            }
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
            if let step {
                if step.optional {
                    Button("Skip for now") {
                        draft = ""
                        chat.skipSetup(context: context)
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal)
                }
                Composer(text: $draft, focused: $focused, isGenerating: false, onSend: {
                    chat.answerSetup(draft, context: context, modelStore: modelStore, settings: settings)
                    draft = ""
                }, onStop: {})
            } else {
                // Every question answered: her closing line is on screen; he starts the chat himself, once
                // her mind is on the phone (N10).
                Button {
                    chat.finishSetup(context: context)
                } label: {
                    Text(modelStore.state == .ready ? "Start talking" : "Start talking when she's downloaded")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(ChatColors.outgoing(.dark))
                .disabled(modelStore.state != .ready)
                .padding()
            }
        }
        .onAppear {
            chat.startSetupIfNeeded(context: context)
            focused = true
        }
    }
}

/// Setup's top line while her mind downloads (N10): "Her mind · 37%" and a thin bar, or what went wrong.
private struct SetupDownloadBar: View {
    @Environment(ModelStore.self) private var modelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch modelStore.state {
            case .downloading(let fraction):
                Text("Her mind · \(Int(fraction * 100))%")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                ProgressView(value: fraction).tint(Theme.accentTint)
            case .checking:
                Text("Her mind · checking the download…").font(.caption).foregroundStyle(.secondary)
                ProgressView().progressViewStyle(.linear).tint(Theme.accentTint)
            case .failed:
                HStack {
                    Text("Her download stopped.").font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button("Try again") { modelStore.retry() }.font(.caption.bold())
                }
            case .missing, .ready:
                EmptyView()
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
    }
}

/// One entry in the composer's + menu.
struct ComposerAction: Identifiable {
    let title: String
    let systemImage: String
    var subtitle: String = ""
    /// The round icon's color in the + panel.
    var tint: Color = Theme.accent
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
    /// The main chat's + panel: Camera and Photos, then these. Empty shows the paperclip.
    var create: [ComposerAction] = []
    /// The main chat's link button beside the + (his request: one tap, no sheet). A system PasteButton,
    /// so iOS never asks "Allow Paste"; it hands over the copied text and the chat does the rest.
    var onPasteLink: ((String) -> Void)? = nil
    /// The main chat's camera button (his rule): armed, the next message asks her for a photo. Nil hides it.
    var photoArmed: Binding<Bool>? = nil
    /// Her photo model is ready, so the camera button can be armed.
    var canAskPhoto = false
    /// The main chat's eye (discreet mode): hides every photo and video in the chat. False hides it.
    var discreet = false
    /// The main chat's mood emoji shortcuts on top of the + panel: one tap sends that emoji alone. Nil hides them.
    var onMood: ((String) -> Void)? = nil
    @State private var showTray = false
    @State private var showCreate = false
    @Environment(\.colorScheme) private var scheme

    @State private var showCamera = false
    @State private var showPhotos = false
    @State private var photoItem: PhotosPickerItem?
    /// What was in the box when Send was tapped, for a moment after. The keyboard can commit its
    /// pending autocorrect or inline prediction just after the chat empties the box, which put the
    /// sent words straight back.
    @State private var justSent: (text: String, until: Date)?

    private func sendTapped() {
        let sent = text.trimmingCharacters(in: .whitespacesAndNewlines)
        onSend()
        guard !sent.isEmpty else { return }
        justSent = (sent, Date().addingTimeInterval(0.8))
        clearIfEcho(text)
        // A second pass on the next turn of the run loop, after the keyboard's own commit.
        Task { @MainActor in
            await Task.yield()
            clearIfEcho(text)
        }
    }

    /// Empties the box when the sent words come back on their own (the same words, or them plus a word
    /// the keyboard predicted), only in that short moment after Send.
    private func clearIfEcho(_ new: String) {
        guard let echo = justSent else { return }
        guard Date() < echo.until else { justSent = nil; return }
        let now = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !now.isEmpty else { return }
        if now.hasPrefix(echo.text) || echo.text.hasPrefix(now) { text = "" } else { justSent = nil }
    }

    /// Can he attach a photo for her to see right now (or be offered the vision download)?
    private var canAttach: Bool {
        guard let attach else { return false }
        return (allowsQueue || !isGenerating) && attach.visionState != .checking && !isDownloading(attach.visionState)
    }

    /// The + panel, Messages-style: Camera and Photos (a picture for her to see and react to), then what the chat adds (Song, Link, Send her a book, Send later).
    private var panelRows: [ComposerAction] {
        var rows: [ComposerAction] = []
        if let attach, canAttach {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                rows.append(ComposerAction(title: "Camera", systemImage: "camera.fill", subtitle: "Take one for her to see", tint: .gray) {
                    if attach.visionState == .ready { showCamera = true } else { askVision = true }
                })
            }
            rows.append(ComposerAction(title: "Photos", systemImage: "photo.on.rectangle", subtitle: "Send her a picture; she reacts", tint: .orange) {
                if attach.visionState == .ready { showPhotos = true } else { askVision = true }
            })
        }
        return rows + create
    }
    @State private var askVision = false

    /// A mood emoji tapped on the + panel: the panel closes and the emoji goes as his whole message.
    private var moodSender: ((String) -> Void)? {
        guard let onMood else { return nil }
        return { (emoji: String) in
            showCreate = false
            onMood(emoji)
        }
    }

    private var hasPhoto: Bool { attach?.pendingPhoto.wrappedValue != nil }
    private var isPhotoArmed: Bool { photoArmed?.wrappedValue == true }
    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (hasPhoto && attach?.visionState == .ready)
            || (isPhotoArmed && !hasPhoto)
    }

    var body: some View {
        content.onChange(of: text) { _, new in clearIfEcho(new) }
    }

    private var content: some View {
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
            if isPhotoArmed, !hasPhoto {
                armedNote
            }
            row
        }
        .sheet(isPresented: $showCreate) {
            PlusPanel(items: panelRows, onPick: { item in
                showCreate = false
                // After the panel has gone, so whatever it opens (another sheet or a picker) can show.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { item.action() }
            }, onMood: moodSender)
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) {
            guard let item = photoItem else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { attach?.pendingPhoto.wrappedValue = data }
                photoItem = nil
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { data in
                showCamera = false
                if let data { attach?.pendingPhoto.wrappedValue = data }
            }
            .ignoresSafeArea()
        }
        .confirmationDialog("Let her see your photos?", isPresented: $askVision, titleVisibility: .visible) {
            Button("Download (\(attach?.visionSizeText ?? ""))") { attach?.onNeedVision() }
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
    /// A round button; the visible circle can be smaller than 44 pt but the tap target stays 44.
    private func roundButton(_ symbol: String, fill: Color, tint: Color, size: CGFloat = 19, diameter: CGFloat = 44) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: diameter, height: diameter)
            .background(fill, in: Circle())
            .frame(width: max(diameter, 40), height: 44)
            .contentShape(Rectangle())
    }

    /// Right of the text box: Stop while she's busy (and nothing new to queue), Send otherwise
    /// (dimmed until there's something to send). Dictation is the keyboard's own mic (his call).
    @ViewBuilder
    private var trailingButton: some View {
        if isGenerating && !(allowsQueue && canSend) {
            Button(action: onStop) {
                roundButton("stop.fill", fill: Color(.tertiarySystemFill), tint: .primary, size: 16)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop")
        } else {
            Button {
                sendTapped()
            } label: {
                roundButton("arrow.up", fill: canSend ? ChatColors.outgoing(scheme) : Color(.tertiarySystemFill),
                            tint: canSend ? .white : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("Send")
        }
    }

    /// Shown while the camera button is armed: what Send will do, and a way to turn it off.
    private var armedNote: some View {
        HStack(spacing: 8) {
            Image(systemName: "camera.fill").foregroundStyle(Theme.accentTint)
            Text("Photo request: she answers your next message with a photo")
                .font(.footnote)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                photoArmed?.wrappedValue = false
            } label: {
                Image(systemName: "xmark.circle.fill").font(.body).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel photo request")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.accentTint.opacity(0.16), in: .capsule)
        .padding(.horizontal)
        .padding(.top, 6)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// The camera button beside the composer: tap to arm a photo request, tap again to cancel.
    @ViewBuilder
    private var photoButton: some View {
        if let photoArmed, canAskPhoto, !hasPhoto {
            Button {
                withAnimation(.snappy) { photoArmed.wrappedValue.toggle() }
                if photoArmed.wrappedValue { focused.wrappedValue = true }
            } label: {
                roundButton(photoArmed.wrappedValue ? "camera.fill" : "camera",
                            fill: photoArmed.wrappedValue ? Theme.accent : Color(.tertiarySystemFill),
                            tint: photoArmed.wrappedValue ? .white : .primary, size: 18)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: photoArmed.wrappedValue)
            .accessibilityLabel(photoArmed.wrappedValue ? "Photo request on" : "Ask for a photo")
            .accessibilityHint(photoArmed.wrappedValue ? "Tap to cancel" : "Your next message asks her for a photo")
        }
    }

    /// The main chat's composer, like the Claude app's (his request): one glass box holding the text, which
    /// grows a line at a time up to six, and under it + and the camera on the left, Send on the right
    /// (no mic: he dictates with the keyboard's own). A link pasted into the text still saves to Found at once, so there is no separate link button.
    private var glassBox: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField(isPhotoArmed && !hasPhoto ? "What photo would you like?" : "Message", text: $text, axis: .vertical)
                .font(.body)
                .lineLimit(1...6)
                .focused(focused)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 4)
            HStack(spacing: 6) {
                Button { showCreate = true } label: {
                    roundButton("plus", fill: .white.opacity(0.10), tint: .primary, size: 18, diameter: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add")
                photoButtonSmall
                Spacer(minLength: 0)
                if discreet {
                    DiscreetButton()
                }
                if isGenerating && !(allowsQueue && canSend) {
                    Button(action: onStop) {
                        roundButton("stop.fill", fill: .white.opacity(0.16), tint: .primary, size: 14, diameter: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop")
                } else {
                    Button {
                        sendTapped()
                    } label: {
                        roundButton("arrow.up", fill: canSend ? ChatColors.outgoing(scheme) : .white.opacity(0.10),
                                    tint: canSend ? .white : .secondary, size: 17, diameter: 36)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .accessibilityLabel("Send")
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)
        }
        .modifier(GlassField(cornerRadius: 26))
        .contentShape(.rect(cornerRadius: 26))
        .onTapGesture { focused.wrappedValue = true }
        .tint(ChatColors.outgoing(scheme))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    /// The camera toggle at toolbar size, inside the glass box.
    @ViewBuilder
    private var photoButtonSmall: some View {
        if let photoArmed, canAskPhoto, !hasPhoto {
            Button {
                withAnimation(.snappy) { photoArmed.wrappedValue.toggle() }
                if photoArmed.wrappedValue { focused.wrappedValue = true }
            } label: {
                roundButton(photoArmed.wrappedValue ? "camera.fill" : "camera",
                            fill: photoArmed.wrappedValue ? Theme.accent : .white.opacity(0.10),
                            tint: photoArmed.wrappedValue ? .white : .primary, size: 16, diameter: 36)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: photoArmed.wrappedValue)
            .accessibilityLabel(photoArmed.wrappedValue ? "Photo request on" : "Ask for a photo")
            .accessibilityHint(photoArmed.wrappedValue ? "Tap to cancel" : "Your next message asks her for a photo")
        }
    }

    @ViewBuilder
    private var row: some View {
        if !create.isEmpty {
            glassBox
        } else {
            plainRow
        }
    }

    private var plainRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if !create.isEmpty {
                Button { showCreate = true } label: {
                    roundButton("plus", fill: Color(.tertiarySystemFill), tint: .primary, size: 20)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add")
                if let onPasteLink {
                    PasteButton(payloadType: String.self) { strings in
                        let text = strings.first ?? ""
                        Task { @MainActor in onPasteLink(text) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .tint(ChatColors.outgoing(scheme))
                    .frame(height: 44)
                    .accessibilityLabel("Paste a link")
                    .accessibilityHint("Saves the link you copied in one tap")
                }
                photoButton
            } else if let attach, allowsQueue || !isGenerating {
                Button { attachTapped(attach) } label: {
                    roundButton("paperclip", fill: Color(.tertiarySystemFill), tint: .primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Attach a photo")
            }
            // One line that grows as he types (up to six), Messages-style.
            TextField(isPhotoArmed && !hasPhoto ? "What photo would you like?" : "Message", text: $text, axis: .vertical)
                .font(.body)
                .lineLimit(1...6)
                .focused(focused)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(minHeight: 44)
                .modifier(GlassField())
            trailingButton
        }
        .tint(ChatColors.outgoing(scheme))
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

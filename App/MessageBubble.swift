import SwiftUI
import UIKit
import HopeCore

struct MessageBubble: View {
    let text: String
    let role: ChatRole
    var isStreaming = false

    var body: some View {
        let shown = isStreaming ? ImagePrompt.visibleWhileStreaming(text) : ImagePrompt.extractMarker(text).text
        if shown.isEmpty && isStreaming {
            // Before the first words (model loading, warm-up, a queued reply): only the three
            // typing dots, never a spinner.
            HStack {
                TypingBubble().accessibilityLabel("She's typing")
                Spacer(minLength: 48)
            }
        } else {
            bubble(shown)
        }
    }

    private func bubble(_ shown: String) -> some View {
        HStack {
            if role == .user { Spacer(minLength: 48) }
            Group {
                if isStreaming {
                    // No selection and no implicit animation while the text grows: each batch
                    // simply appears, so lines don't slide or bounce as they wrap.
                    Text(shown)
                        .transaction { $0.animation = nil }
                } else {
                    Text(shown)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(role == .user ? Color.pink.opacity(0.85) : Color(white: 0.17), in: .rect(cornerRadius: 18))
            .foregroundStyle(.white)
            if role != .user { Spacer(minLength: 48) }
        }
    }
}

/// One text message. Reads the live reply only while it is the one streaming, so a token batch
/// redraws this row alone, not the whole chat. Its identity is the message id throughout, so the
/// bubble stays put when streaming ends.
struct TextRow: View {
    let message: ChatMessage
    let isStreaming: Bool
    let live: LiveReply
    var onGrow: () -> Void = {}

    var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 4) {
            if let url = ChatController.attachmentURL(message) {
                AttachmentThumb(url: url)
            }
            if let note = message.attachmentNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if isStreaming || !message.text.isEmpty {
                MessageBubble(text: isStreaming ? live.text : message.text, role: message.role, isStreaming: isStreaming)
            }
        }
        .onChange(of: isStreaming ? live.text.count : -1) { onGrow() }
    }
}

/// A photo she sent, with the short caption she wrote for it. Her image description is never shown.
/// Read from the app's own protected folder; it never leaves the app. Tap to open full screen.
struct PhotoBubble: View {
    let message: ChatMessage
    let progress: Double?
    /// Live details of this photo's render (loading, percent, time left), when it's the one rendering.
    var info: ChatController.RenderInfo? = nil
    /// Shown as Try again on a photo that didn't come out.
    var onRetry: (() -> Void)? = nil
    @Environment(\.openImage) private var openImage

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18).fill(Color(white: 0.12))
                    if message.imageIsAnimated, let url = ChatController.imageURL(message) {
                        ChatGIFView(url: url)
                            .frame(width: 240, height: 240)
                            .clipShape(.rect(cornerRadius: 18))
                            .opacity(progress == nil ? 1 : 0.35)
                    } else if let url = ChatController.imageURL(message), let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 240, height: 240)
                            .clipShape(.rect(cornerRadius: 18))
                            .opacity(progress == nil ? 1 : 0.35)
                    }
                    if let progress {
                        RenderProgressCard(progress: info?.fraction ?? progress, info: info)
                    } else if message.imageFileName == nil {
                        VStack(spacing: 10) {
                            Text(message.imageNote ?? "Photo")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            if let onRetry {
                                Button("Try again", systemImage: "arrow.clockwise", action: onRetry)
                                    .font(.footnote.bold())
                                    .buttonStyle(.bordered)
                            }
                        }
                        .padding()
                    }
                }
                .frame(width: 240, height: 240)
                .contentShape(.rect(cornerRadius: 18))
                .onTapGesture {
                    guard progress == nil, let url = ChatController.imageURL(message),
                          FileManager.default.fileExists(atPath: url.path) else { return }
                    openImage(ViewedImage(url: url, messageID: message.id))
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Opens the photo full screen")
                let caption = ImagePrompt.extractMarker(message.text).text
                if !caption.isEmpty {
                    Text(caption)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(white: 0.17), in: .rect(cornerRadius: 18))
                        .foregroundStyle(.white)
                        .frame(maxWidth: 240, alignment: .leading)
                }
            }
            Spacer(minLength: 48)
        }
    }
}

struct ProgressRing: View {
    let fraction: Double
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.2), lineWidth: 5)
            Circle()
                .trim(from: 0, to: max(0.02, fraction))
                .stroke(Color.pink, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.2), value: fraction)
        }
        .accessibilityLabel("Photo \(Int(fraction * 100)) percent")
    }
}

/// The photo placeholder while she takes it: a ring that fills to the real step percent, with the
/// percent inside and the time left (or "getting her camera ready") just under it.
struct RenderProgressCard: View {
    let progress: Double
    let info: ChatController.RenderInfo?
    @Environment(ChatController.self) private var chat
    /// "Drawing 7/24", "Loading picture model… 1:20", or what it's waiting for (this photo's only).
    private var status: String? { info == nil ? nil : chat.pictureStatus }

    private var loading: Bool { info?.loading ?? (progress <= 0) }

    private var detail: String {
        if let status, info?.loading ?? true { return status }
        if let status, let info, let left = info.secondsLeft {
            return status + (left < 60 ? " · under a minute" : " · about \(Int((left / 60).rounded(.up))) min")
        }
        if let status { return status }
        guard let info else { return "Taking the photo" }
        if info.loading {
            return info.firstLoad ? "Getting her camera ready.\nThe first photo with this model can take several minutes." : "Getting her camera ready"
        }
        guard let left = info.secondsLeft else { return "Taking the photo" }
        if left < 60 { return "under a minute" }
        return "about \(Int((left / 60).rounded(.up))) min"
    }

    var body: some View {
        // Redrawn every few seconds so the time left keeps counting down between steps.
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            VStack(spacing: 10) {
                ZStack {
                    ProgressRing(fraction: loading ? 0 : progress)
                    if loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.callout.monospacedDigit().bold())
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 72, height: 72)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loading ? detail : "Taking the photo, \(Int((progress * 100).rounded())) percent, \(detail)")
    }
}

/// Her GIF in the chat, playing. Frames are read at bubble size off the main thread.
struct ChatGIFView: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                AnimatedImageView(image: image)
            } else {
                Color(white: 0.12)
            }
        }
        .task(id: url) {
            let url = url
            image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = try? Data(contentsOf: url), let frames = GIFTools.frames(data, maxSide: 480) else { return nil }
                let images = frames.images.map { UIImage(cgImage: $0) }
                return images.count == 1 ? images[0] : UIImage.animatedImage(with: images, duration: frames.delays.reduce(0, +))
            }.value
        }
    }
}

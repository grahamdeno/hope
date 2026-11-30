import SwiftUI
import UIKit
import HopeCore

struct MessageBubble: View {
    let text: String
    let role: ChatRole
    var isStreaming = false

    var body: some View {
        HStack {
            if role == .user { Spacer(minLength: 48) }
            Group {
                let shown = isStreaming ? ImagePrompt.visibleWhileStreaming(text) : ImagePrompt.extractMarker(text).text
                if shown.isEmpty && isStreaming {
                    ProgressView().controlSize(.small)
                } else if isStreaming {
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
    /// Shown as Try again on a photo that didn't come out.
    var onRetry: (() -> Void)? = nil
    @Environment(\.openImage) private var openImage

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18).fill(Color(white: 0.12))
                    if let url = ChatController.imageURL(message), let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 240, height: 240)
                            .clipShape(.rect(cornerRadius: 18))
                            .opacity(progress == nil ? 1 : 0.35)
                    }
                    if let progress {
                        ProgressRing(fraction: progress)
                            .frame(width: 56, height: 56)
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

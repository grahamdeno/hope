import SwiftUI
import UIKit
import HopeCore

/// Bubble colors. His bubbles are plum (his request, in place of Messages blue): #8E4585 solid for
/// buttons, and a soft top-to-bottom gradient #9B4D92 to #7B3F8C on bubbles, like iMessage's. White text
/// on every stop passes WCAG AA (about 5.4:1 at the lightest, 7.3:1 at the darkest).
/// Incoming is #E9E9EB in light with black text, and #26262A in dark with white text.
enum ChatColors {
    static func outgoing(_ scheme: ColorScheme) -> Color {
        Color(red: 142.0 / 255, green: 69.0 / 255, blue: 133.0 / 255)
    }

    /// His bubble fill: plum with a gentle gradient.
    static func outgoingFill(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(colors: [Color(red: 155.0 / 255, green: 77.0 / 255, blue: 146.0 / 255),
                                Color(red: 123.0 / 255, green: 63.0 / 255, blue: 140.0 / 255)],
                       startPoint: .top, endPoint: .bottom)
    }

    static func incoming(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 38.0 / 255, green: 38.0 / 255, blue: 42.0 / 255)
            : Color(red: 233.0 / 255, green: 233.0 / 255, blue: 235.0 / 255)
    }

    static func foreground(outgoing: Bool, _ scheme: ColorScheme) -> Color {
        if outgoing || scheme == .dark { return .white }
        return .black
    }
}

/// A centered time line between messages, Messages-style: "Today 3:42 PM", "Yesterday 9:10 PM",
/// the weekday within a week, else the date.
struct ChatTimeLabel: View {
    let date: Date

    /// The day part (bold in Messages) and the time.
    private var parts: (day: String, time: String) {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return ("Today", time) }
        if calendar.isDateInYesterday(date) { return ("Yesterday", time) }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: .now)).day,
           days < 7 {
            return (date.formatted(.dateTime.weekday(.wide)), time)
        }
        return (date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()), "at " + time)
    }

    var body: some View {
        let parts = parts
        (Text(parts.day).fontWeight(.semibold) + Text(" " + parts.time))
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }
}

/// The bubble outline: a rounded rectangle, with the Messages tail at the bottom corner on the
/// sender's side when it is the last bubble of a run.
struct ChatBubbleShape: Shape {
    let outgoing: Bool
    let tail: Bool

    func path(in rect: CGRect) -> Path {
        let body = Path(roundedRect: rect, cornerRadius: 18, style: .continuous)
        guard tail else { return body }
        // Drawn for his side (bottom right), mirrored for hers.
        var hook = Path()
        let x = rect.maxX, y = rect.maxY
        hook.move(to: CGPoint(x: x - 14, y: y - 12))
        hook.addLine(to: CGPoint(x: x - 2, y: y - 14))
        hook.addQuadCurve(to: CGPoint(x: x + 5, y: y), control: CGPoint(x: x - 1, y: y - 3))
        hook.addQuadCurve(to: CGPoint(x: x - 16, y: y - 1), control: CGPoint(x: x - 6, y: y + 1))
        hook.closeSubpath()
        if !outgoing {
            hook = hook.applying(CGAffineTransform(translationX: rect.minX + rect.maxX, y: 0).scaledBy(x: -1, y: 1))
        }
        return body.union(hook)
    }
}

struct MessageBubble: View {
    let text: String
    let role: ChatRole
    var isStreaming = false
    /// The last bubble of a run from the same person gets the Messages tail.
    var tail = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if isStreaming {
            // His request: her reply arrives whole, like a text, never word by word. While she
            // writes (and while the reply is checked) only the three typing dots show, never a spinner.
            HStack {
                TypingBubble().accessibilityLabel("She's typing")
                Spacer(minLength: 48)
            }
        } else {
            bubble(PhoneAction.strip(ImagePrompt.extractMarker(text).text))
        }
    }

    private func bubble(_ shown: String) -> some View {
        HStack {
            if role == .user { Spacer(minLength: 48) }
            Text(shown)
                .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                role == .user ? AnyShapeStyle(ChatColors.outgoingFill(colorScheme)) : AnyShapeStyle(ChatColors.incoming(colorScheme)),
                in: ChatBubbleShape(outgoing: role == .user, tail: tail)
            )
            .foregroundStyle(ChatColors.foreground(outgoing: role == .user, colorScheme))
            if role != .user { Spacer(minLength: 48) }
        }
    }
}

/// One text message. While it is the one being written it shows only the typing dots (her reply
/// arrives whole), and it never reads the live text, so nothing redraws per token. Its identity is
/// the message id throughout, so the dots turn into the finished bubble in place.
struct TextRow: View {
    let message: ChatMessage
    let isStreaming: Bool
    var tail = false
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
                MessageBubble(text: isStreaming ? "" : message.text, role: message.role, isStreaming: isStreaming, tail: tail)
            }
            if !isStreaming, message.role == .assistant, !message.text.isEmpty {
                // Her voice (Settings > Her voice): shown only once it's downloaded.
                SpeakButton(message: message)
            }
            if !isStreaming, message.role == .assistant, message.phoneAction != nil {
                PhoneActionCard(message: message)
            }
        }
        // The whole reply appears at once: keep the end in view as the dots become the bubble.
        .onChange(of: isStreaming) { onGrow() }
    }
}

/// A photo she sent, with the short caption she wrote for it. Her image description is never shown.
/// Read from the app's own protected folder; it never leaves the app. Tap to open full screen.
struct PhotoBubble: View {
    let message: ChatMessage
    let progress: Double?
    @Environment(\.colorScheme) private var colorScheme
    /// Live details of this photo's render (loading, percent, time left), when it's the one rendering.
    var info: ChatController.RenderInfo? = nil
    /// Set while this photo is on screen for the judge, before it is saved.
    var review: ChatController.PhotoCheck? = nil
    /// Keep or Let it go for the photo under check.
    var onReviewChoice: ((PhotoReviewChoice) -> Void)? = nil
    /// Shown as Try again on a photo that didn't come out.
    var onRetry: (() -> Void)? = nil
    @Environment(\.openImage) private var openImage

    /// The saved photo wins once it has a file. Until then, the check copy is what he sees.
    private var shownURL: URL? {
        if message.imageFileName == nil, let review { return review.url }
        return ChatController.imageURL(message)
    }

    /// A finished photo's frame: 240 wide at its own shape, between 160 and 320 tall.
    private func bareSize(_ image: UIImage) -> CGSize {
        guard image.size.width > 0 else { return CGSize(width: 240, height: 240) }
        return CGSize(width: 240, height: min(320, max(160, 240 * image.size.height / image.size.width)))
    }

    var body: some View {
        let image = message.imageIsAnimated ? nil : shownURL.flatMap { UIImage(contentsOfFile: $0.path) }
        // His order (2026-12-08): her words first, then a status bubble that updates while the photo is
        // made, then the photo at full size, frosted while it's checked. The status bubble goes once
        // the photo shows.
        let checking = review != nil && image != nil
        let finished = image != nil && review == nil && progress == nil
        let redrawingOld = image != nil && review == nil && progress != nil
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                let caption = ImagePrompt.extractMarker(message.text).text
                if !caption.isEmpty {
                    Text(caption)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(ChatColors.incoming(colorScheme), in: ChatBubbleShape(outgoing: false, tail: false))
                        .foregroundStyle(ChatColors.foreground(outgoing: false, colorScheme))
                        .frame(maxWidth: 240, alignment: .leading)
                }
                if message.imageIsAnimated, let url = ChatController.imageURL(message) {
                    // A still of the first frame. The GIF plays only in the full-screen viewer.
                    ChatFrameStill(url: url)
                        .frame(width: 240, height: 240)
                        .clipShape(.rect(cornerRadius: 18))
                        .overlay(alignment: .bottomLeading) { ChatGIFMark() }
                        .discreet()
                        .opacity(progress == nil ? 1 : 0.35)
                        .contentShape(.rect(cornerRadius: 18))
                        .onTapGesture { openFullScreen() }
                        .accessibilityLabel("GIF")
                        .accessibilityAddTraits(progress == nil ? AccessibilityTraits.isButton : [])
                        .accessibilityHint("Opens the GIF full screen")
                } else if let image, checking || finished || redrawingOld {
                    let size = bareSize(image)
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size.width, height: size.height)
                        // Frosted until the check passes: a photo that fails is never shown clear.
                        .blur(radius: checking ? 16 : 0, opaque: true)
                        .clipShape(.rect(cornerRadius: 18))
                        .overlay {
                            if checking { CheckingChip() }
                        }
                        .discreet()
                        .opacity(redrawingOld ? 0.35 : 1)
                        .animation(.easeOut(duration: 0.35), value: checking)
                        .contentShape(.rect(cornerRadius: 18))
                        .onTapGesture { if finished { openFullScreen() } }
                        .accessibilityLabel(checking ? "Photo, frosted while it's checked" : "Photo")
                        .accessibilityAddTraits(finished ? AccessibilityTraits.isButton : [])
                        .accessibilityHint(finished ? "Opens the photo full screen" : "")
                }
                if let review, review.judging {
                    PhotoReviewBar(check: review, onChoice: { onReviewChoice?($0) })
                }
                if !checking, let progress {
                    PhotoStatusBubble(progress: progress, info: info)
                } else if !checking, image == nil, message.imageFileName == nil {
                    PhotoNoteBubble(note: message.imageNote ?? "Photo", onRetry: onRetry)
                }
            }
            .animation(.easeOut(duration: 0.3), value: checking)
            .animation(.easeOut(duration: 0.3), value: progress == nil)
            Spacer(minLength: 48)
        }
    }

    private func openFullScreen() {
        guard review == nil, progress == nil, let url = ChatController.imageURL(message),
              FileManager.default.fileExists(atPath: url.path) else { return }
        openImage(ViewedImage(url: url, messageID: message.id))
    }
}

/// On the frosted photo while it's checked: a small glass chip with a spinner.
private struct CheckingChip: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini).tint(.white)
            Text("Checking").font(.caption.weight(.semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: .capsule)
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)
    }
}

/// The live status bubble while her photo is made (his request): one plain line that changes from
/// warming up to drawing to finishing to the check, a thin bar while drawing, and the technical line
/// (steps, clock) when he taps it.
struct PhotoStatusBubble: View {
    let progress: Double
    let info: ChatController.RenderInfo?
    @Environment(ChatController.self) private var chat
    @Environment(\.colorScheme) private var colorScheme
    @State private var showDetails = false

    var body: some View {
        // Redrawn every few seconds so the time left keeps counting down between steps.
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let phase = info == nil ? nil : chat.picturePhase
            let line = PhotoStatusLine.line(phase: phase, fraction: progress,
                                            secondsLeft: info?.secondsLeft, firstLoad: info?.firstLoad ?? false,
                                            retryNote: info?.retryNote)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    icon(line.stage)
                    Text(line.title)
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                if let fraction = line.fraction {
                    ProgressView(value: min(max(fraction, 0), 1))
                        .tint(.pink)
                        .frame(width: 180)
                }
                if let detail = line.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                if showDetails, let technical = info == nil ? nil : chat.pictureStatus {
                    Text(technical).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .animation(.easeOut(duration: 0.25), value: line.stage)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .foregroundStyle(ChatColors.foreground(outgoing: false, colorScheme))
            .background(ChatColors.incoming(colorScheme).opacity(0.6), in: ChatBubbleShape(outgoing: false, tail: true))
            .frame(maxWidth: 260, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture { showDetails.toggle() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([line.title, line.detail].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint("Shows more detail")
        }
    }

    @ViewBuilder private func icon(_ stage: PhotoStatusLine.Stage) -> some View {
        switch stage {
        case .warming, .redrawing: ProgressView().controlSize(.small)
        case .cooling: Image(systemName: "thermometer.medium").foregroundStyle(.orange)
        case .drawing: Image(systemName: "paintbrush.pointed.fill").foregroundStyle(.pink)
        case .finishing: Image(systemName: "sparkles").foregroundStyle(.pink)
        case .checking: Image(systemName: "checkmark.shield").foregroundStyle(.secondary)
        }
    }
}

/// A photo that didn't come out (or is waiting): the reason in a quiet bubble, with Try again.
private struct PhotoNoteBubble: View {
    let note: String
    let onRetry: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(note)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let onRetry {
                Button("Try again", systemImage: "arrow.clockwise", action: onRetry)
                    .font(.footnote.bold())
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(ChatColors.incoming(colorScheme).opacity(0.6), in: ChatBubbleShape(outgoing: false, tail: true))
        .frame(maxWidth: 260, alignment: .leading)
    }
}

/// Keep and Let it go, under the photo, while the judge is looking. Keep is absent once the answer
/// may show anyone under 18.
private struct PhotoReviewBar: View {
    let check: ChatController.PhotoCheck
    let onChoice: (PhotoReviewChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if check.offerKeep {
                    choiceButton("Keep", choice: .keep,
                                 hint: "Keeps this picture even if the check would drop it for another woman or a broken body")
                }
                choiceButton("Let it go", choice: .letGo, hint: "Leaves this picture to the check")
            }
        }
        .frame(maxWidth: 240, alignment: .leading)
    }

    private func choiceButton(_ title: String, choice: PhotoReviewChoice, hint: String) -> some View {
        let chosen = check.choice == choice
        return Button(title) { onChoice(choice) }
            .font(.footnote.bold())
            .buttonStyle(.bordered)
            .tint(chosen ? Color.pink : Color.secondary)
            .controlSize(.small)
            .accessibilityHint(hint)
            .accessibilityAddTraits(chosen ? AccessibilityTraits.isSelected : [])
    }
}

struct ProgressRing: View {
    let fraction: Double
    var lineWidth: CGFloat = 5
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.2), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.02, fraction))
                .stroke(Color.pink, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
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
    /// In the small placeholder bubble: a smaller ring and one line of status.
    var compact = false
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
            VStack(spacing: compact ? 6 : 10) {
                ZStack {
                    ProgressRing(fraction: loading ? 0 : progress, lineWidth: compact ? 3.5 : 5)
                    if loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font((compact ? Font.caption2 : Font.callout).monospacedDigit().bold())
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: compact ? 44 : 72, height: compact ? 44 : 72)
                Text(detail)
                    .font(compact ? .caption2 : .caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(compact ? 2 : nil)
                    .padding(.horizontal, 12)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loading ? detail : "Taking the photo, \(Int((progress * 100).rounded())) percent, \(detail)")
    }
}


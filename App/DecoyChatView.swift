import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import HopeCore

/// Shows the decoy chat in its own window above everything in Hope (including any sheet or
/// full-screen viewer that was open), so the real app keeps running underneath but is never on
/// screen. The secret pattern is watched for by a gesture recognizer on that window that never
/// claims a touch: scrolling, typing and tapping in the decoy work as usual while it listens.
@MainActor
final class DecoyWindow {
    static let shared = DecoyWindow()
    private var window: UIWindow?

    var isShowing: Bool { window != nil }

    func show(onPattern: @escaping () -> Void) {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        // Put away the real app's keyboard so it doesn't come up over the decoy.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let host = UIHostingController(rootView: DecoyChatView())
        host.view.backgroundColor = .systemBackground
        host.view.accessibilityViewIsModal = true
        let w = UIWindow(windowScene: scene)
        w.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
        w.rootViewController = host
        let recognizer = SecretPatternRecognizer { cells in
            if DecoyPatternStore.matches(cells) { onPattern() }
        }
        w.addGestureRecognizer(recognizer)
        w.makeKeyAndVisible()
        window = w
    }

    func hide() {
        guard let w = window else { return }
        w.endEditing(true)
        w.isHidden = true
        let scene = w.windowScene
        window = nil
        scene?.windows.first { $0 !== w && $0.windowLevel == .normal && !$0.isHidden }?.makeKey()
    }
}

/// Watches one-finger strokes anywhere on the decoy window and reports the invisible-grid cells
/// each one passed through. It never begins, so it never takes a touch away from the decoy's own
/// controls; it only listens.
private final class SecretPatternRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let onStroke: ([Int]) -> Void
    private var points: [DecoyPattern.Point] = []
    private var tracking = false

    init(onStroke: @escaping ([Int]) -> Void) {
        self.onStroke = onStroke
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    private func normalized(_ touch: UITouch) -> DecoyPattern.Point? {
        guard let view, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let loc = touch.location(in: view)
        return DecoyPattern.Point(x: Double(loc.x / view.bounds.width), y: Double(loc.y / view.bounds.height))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let active = event.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? touches.count
        if tracking || active > 1 || touches.count > 1 {
            // A second finger: not a pattern.
            tracking = false
            points = []
            state = .failed
            return
        }
        tracking = true
        points = touches.first.flatMap(normalized).map { [$0] } ?? []
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracking, let touch = touches.first else { return }
        for t in event.coalescedTouches(for: touch) ?? [touch] {
            if let p = normalized(t) { points.append(p) }
        }
        if points.count > 4000 { points.removeFirst(points.count - 4000) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if tracking, let p = touches.first.flatMap(normalized) { points.append(p) }
        finish(evaluate: tracking)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        // A scroll in the decoy cancels touches to its views; the stroke so far still counts.
        finish(evaluate: tracking)
    }

    private func finish(evaluate: Bool) {
        let stroke = points
        tracking = false
        points = []
        state = .failed
        guard evaluate else { return }
        let cells = DecoyPattern.cells(from: stroke)
        if DecoyPattern.isUsable(cells) { onStroke(cells) }
    }

    override func reset() {
        super.reset()
        tracking = false
        points = []
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The decoy: an ordinary-looking text thread with a friend about the weather and errands. It
/// scrolls, the keyboard works and messages send; replies are canned small talk from `DecoyChat`
/// and never use the chat model, her persona, or anything stored in Hope. Nothing on screen hints
/// at another mode. The conversation starts fresh each time it appears and is never saved.
struct DecoyChatView: View {
    private struct Bubble: Identifiable, Equatable {
        let id = UUID()
        let fromMe: Bool
        let text: String
    }

    @State private var bubbles: [Bubble] = DecoyChat.opening.map { Bubble(fromMe: $0.fromMe, text: $0.text) }
    @State private var draft = ""
    @State private var turn = Int.random(in: 0..<20)
    @State private var typing = false
    @State private var covered = UIApplication.shared.applicationState != .active
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        Text("Today")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                        ForEach(bubbles) { bubble in
                            row(bubble).id(bubble.id)
                        }
                        if typing {
                            HStack {
                                Text("•••")
                                    .font(.headline)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
                                Spacer()
                            }
                            .id("typing")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .onChange(of: bubbles) { scrollToEnd(proxy) }
                .onChange(of: typing) { scrollToEnd(proxy) }
                .onChange(of: focused) { if focused { scrollToEnd(proxy) } }
            }
            composer
        }
        .background(Color(.systemBackground))
        .overlay {
            // Same cover as the real app in the app switcher.
            if covered { PrivacyCover() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in covered = true }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in covered = false }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.left")
                .font(.body.weight(.semibold))
                .foregroundStyle(.tint)
            Circle()
                .fill(Color.gray.opacity(0.35))
                .frame(width: 34, height: 34)
                .overlay(Text(String(DecoyChat.contactName.prefix(1))).font(.subheadline.weight(.semibold)).foregroundStyle(.white))
            Text(DecoyChat.contactName)
                .font(.headline)
            Spacer()
            Image(systemName: "phone")
                .foregroundStyle(.tint)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func row(_ bubble: Bubble) -> some View {
        HStack {
            if bubble.fromMe { Spacer(minLength: 50) }
            Text(bubble.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(bubble.fromMe ? Color.white : Color.primary)
                .background(bubble.fromMe ? Color.accentColor : Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
            if !bubble.fromMe { Spacer(minLength: 50) }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($focused)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        bubbles.append(Bubble(fromMe: true, text: text))
        let reply = DecoyChat.reply(to: text, turn: turn)
        let delay = DecoyChat.replyDelay(turn: turn)
        turn += 1
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.6))
            typing = true
            try? await Task.sleep(for: .seconds(delay))
            typing = false
            bubbles.append(Bubble(fromMe: false, text: reply))
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            if typing {
                proxy.scrollTo("typing", anchor: .bottom)
            } else if let last = bubbles.last {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }
}

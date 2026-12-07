import SwiftUI
import UIKit

/// A story is being written right now (writeParts, including the cool-down waits between its parts).
/// Other optional work checks this and waits: call prep, her own prepared messages and photos, the
/// photo model's prepare step, Following checks and the Night mode prepare tick. One heavy job at a
/// time keeps the phone cooler (his request).
@MainActor
@Observable
final class StoryWriting {
    static let shared = StoryWriting()
    private(set) var active = false
    /// 0...1, parts finished out of the plan. Moves once per part, never animated.
    private(set) var progress: Double = 0

    static var isOn: Bool { shared.active }

    func begin() {
        active = true
        progress = 0
    }

    func finished(parts done: Int, of planned: Int) {
        progress = planned > 0 ? min(1, max(0, Double(done) / Double(planned))) : 0
    }

    func end() {
        active = false
        progress = 0
    }
}

extension View {
    /// The dark writing screen while she writes a story he's waiting on (his heat request): near
    /// black, the screen dimmed, nothing moving but a thin line that steps once per part. A tap leaves
    /// it; she keeps writing. It closes on its own when the story is done. Settings key storyDarkScreen.
    func storyWritingScreen(isPresented: Binding<Bool>) -> some View {
        modifier(StoryWritingScreenModifier(isPresented: isPresented))
    }
}

private struct StoryWritingScreenModifier: ViewModifier {
    @Binding var isPresented: Bool
    @AppStorage("storyDarkScreen") private var darkScreen = true

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: Binding(get: { isPresented && darkScreen },
                                                     set: { isPresented = $0 })) {
            StoryWritingScreen { isPresented = false }
        }
    }
}

struct StoryWritingScreen: View {
    @Environment(ChatController.self) private var chat
    @Environment(\.scenePhase) private var scenePhase
    var onLeave: () -> Void
    @State private var savedBrightness: CGFloat?
    @State private var savedIdle: Bool?

    var body: some View {
        let writing = StoryWriting.shared
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Spacer()
                Text(chat.literatureNote ?? "Writing the story")
                    .font(.system(.body, design: .serif))
                    .foregroundStyle(.white.opacity(0.35))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.08))
                        Capsule().fill(.white.opacity(0.3))
                            .frame(width: max(2, geo.size.width * writing.progress))
                    }
                }
                .frame(width: 180, height: 2)
                Spacer()
                Text("Tap to leave this screen. She keeps writing.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.2))
                    .padding(.bottom, 24)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onLeave() }
        .transaction { $0.animation = nil }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Leaves the dark screen. She keeps writing.")
        .onAppear(perform: dim)
        .onDisappear(perform: restore)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { dim() } else { restore() }
        }
        .onChange(of: writing.active) { was, now in
            if was && !now { onLeave() }
        }
    }

    private var screen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.screen
    }

    /// Dim, and keep the phone awake so the story isn't moved to the slower background path.
    private func dim() {
        if savedIdle == nil { savedIdle = UIApplication.shared.isIdleTimerDisabled }
        UIApplication.shared.isIdleTimerDisabled = true
        guard let screen else { return }
        if savedBrightness == nil { savedBrightness = screen.brightness }
        screen.brightness = 0.05
    }

    private func restore() {
        if let savedIdle {
            UIApplication.shared.isIdleTimerDisabled = savedIdle
            self.savedIdle = nil
        }
        if let savedBrightness {
            screen?.brightness = savedBrightness
            self.savedBrightness = nil
        }
    }
}

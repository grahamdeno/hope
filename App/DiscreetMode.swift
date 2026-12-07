import SwiftUI
import UIKit
import Observation
import HopeCore

/// Discreet mode (his request): the eye in the chat's message box. On, every photo, GIF and video in the
/// chat (hers, his, and what she shows from Found) sits behind frosted glass, new ones too, until he taps
/// the eye again. Touch and hold one to see it while the finger stays down. Touch and hold the eye for the
/// two ways it turns on by itself. Kept in UserDefaults, so it stays on across launches.
@MainActor
@Observable
final class DiscreetMode {
    static let shared = DiscreetMode()

    private enum Key {
        static let on = "discreet.on"
        static let byAway = "discreet.byAway"
        static let everyOpen = "discreet.everyOpen"
        static let away = "discreet.awayFromHome"
    }

    private let defaults = UserDefaults.standard

    private(set) var isOn: Bool { didSet { defaults.set(isOn, forKey: Key.on) } }
    private var byAway: Bool { didSet { defaults.set(byAway, forKey: Key.byAway) } }
    /// He turned it off by hand since Hope opened: the home zone rule leaves it off until Hope leaves.
    private var heldOff = false
    var everyOpen: Bool { didSet { defaults.set(everyOpen, forKey: Key.everyOpen) } }
    /// The home zone rule (on by default, his request): frosted whenever he's outside his saved home
    /// spot, clear inside it. Does nothing until a home spot is saved.
    var awayFromHome: Bool {
        didSet {
            defaults.set(awayFromHome, forKey: Key.away)
            Task { await checkPlace() }
        }
    }

    private init() {
        isOn = defaults.bool(forKey: Key.on)
        byAway = defaults.bool(forKey: Key.byAway)
        everyOpen = defaults.bool(forKey: Key.everyOpen)
        awayFromHome = defaults.object(forKey: Key.away) as? Bool ?? true
        // A fresh start counts as opening Hope.
        apply(DiscreetAuto.leaving(state, everyOpen: everyOpen, awayRule: awayRule))
    }

    private var state: DiscreetAuto.State { DiscreetAuto.State(isOn: isOn, byAway: byAway) }
    private var awayRule: Bool { awayFromHome && WorldContextCenter.shared.hasSpot(.home) }

    private func apply(_ new: DiscreetAuto.State) {
        if isOn != new.isOn { isOn = new.isOn }
        if byAway != new.byAway { byAway = new.byAway }
    }

    /// His own tap (the eye, its menu, or the two-finger tap). It always wins over the rules.
    func set(_ on: Bool) {
        isOn = on
        byAway = false
        heldOff = !on
    }

    func toggle() { set(!isOn) }

    /// Hope left the screen: turn on now, so nothing shows for a moment when he comes back.
    func appLeft() {
        heldOff = false
        apply(DiscreetAuto.leaving(state, everyOpen: everyOpen, awayRule: awayRule))
    }

    /// Back on screen, and every few minutes while the chat is open: the home zone rule.
    func checkPlace() async {
        guard awayRule else { return }
        let away = await WorldContextCenter.shared.isAwayFromHome()
        apply(DiscreetAuto.check(state, awayRule: awayRule, awayNow: away, heldOff: heldOff))
    }

    /// "Set this place as home" in the eye's menu: saves where he is now (rounded, on this phone only).
    func setHomeHere() async {
        await WorldContextCenter.shared.saveSpot(.home)
        await checkPlace()
    }
}

/// Two fingers tapped anywhere while the chat is open: frost everything at once (his panic tap).
/// A window-level recognizer that never takes touches away from anything else.
struct DiscreetPanicTap: UIViewRepresentable {
    func makeUIView(context: Context) -> WatcherView { WatcherView() }
    func updateUIView(_ uiView: WatcherView, context: Context) {}

    final class WatcherView: UIView, UIGestureRecognizerDelegate {
        private weak var watchedWindow: UIWindow?
        private var recognizer: UITapGestureRecognizer?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window !== watchedWindow else { return }
            if let recognizer { watchedWindow?.removeGestureRecognizer(recognizer) }
            recognizer = nil
            watchedWindow = window
            guard let window else { return }
            let r = UITapGestureRecognizer(target: self, action: #selector(tapped))
            r.numberOfTouchesRequired = 2
            r.cancelsTouchesInView = false
            r.delaysTouchesEnded = false
            r.delegate = self
            window.addGestureRecognizer(r)
            recognizer = r
        }

        @objc private func tapped() {
            guard !DiscreetMode.shared.isOn else { return }
            DiscreetMode.shared.set(true)
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// Frosted glass over one photo, GIF or video still while discreet mode is on. Touch and hold shows it
/// while the finger stays down; letting go hides it again. A plain tap does nothing, so a stray touch
/// never opens it full screen.
struct DiscreetCover: ViewModifier {
    var cornerRadius: CGFloat = 18
    @State private var peeking = false

    func body(content: Content) -> some View {
        let mode = DiscreetMode.shared
        let hidden = mode.isOn && !peeking
        let covered = content
            .blur(radius: hidden ? 44 : 0, opaque: true)
            .saturation(hidden ? 0.25 : 1)
            .overlay {
                if hidden {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        Rectangle().fill(.black.opacity(0.35))
                        VStack(spacing: 6) {
                            Image(systemName: "eye.slash.fill").font(.system(size: 20, weight: .semibold))
                            Text("Hold to see").font(.footnote.weight(.semibold))
                        }
                        .foregroundStyle(.white.opacity(0.85))
                    }
                    .contentShape(Rectangle())
                    // Swallows the tap that would open it full screen.
                    .onTapGesture {}
                }
            }
            .overlay(alignment: .bottom) {
                if mode.isOn && peeking {
                    Text("Let go to hide")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.6), in: .capsule)
                        .padding(.bottom, 10)
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .animation(.easeOut(duration: 0.15), value: hidden)
            .onChange(of: mode.isOn) { peeking = false }
        if mode.isOn {
            covered
                .onLongPressGesture(minimumDuration: 0.25, maximumDistance: 24) {
                    peeking = true
                } onPressingChanged: { pressing in
                    if !pressing { peeking = false }
                }
                .sensoryFeedback(.selection, trigger: peeking) { _, now in now }
                .accessibilityValue(hidden ? "Hidden" : "")
                .accessibilityAction(named: peeking ? "Hide" : "Show") { peeking.toggle() }
        } else {
            covered
        }
    }
}

extension View {
    /// A context menu only while `enabled`. Discreet mode drops the long-press menu on hidden photos, so
    /// touch and hold peeks instead of opening a menu with the photo as its preview.
    @ViewBuilder
    func contextMenu<Items: View>(enabled: Bool, @ViewBuilder _ items: () -> Items) -> some View {
        if enabled { contextMenu(menuItems: items) } else { self }
    }

    /// Hidden behind frosted glass while discreet mode is on.
    func discreet(cornerRadius: CGFloat = 18) -> some View { modifier(DiscreetCover(cornerRadius: cornerRadius)) }
}

/// The eye inside the message box: tap to hide or show every photo and video in the chat; touch and
/// hold for the auto-on choices.
struct DiscreetButton: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let mode = DiscreetMode.shared
        let hasHome = WorldContextCenter.shared.hasSpot(.home)
        Menu {
            Toggle(isOn: Binding(get: { mode.isOn }, set: { mode.set($0) })) {
                Label("Hide photos and videos", systemImage: "eye.slash")
            }
            Section("Turn on by itself") {
                Toggle(isOn: Binding(get: { mode.awayFromHome }, set: { mode.awayFromHome = $0 })) {
                    Text("Whenever I'm away from home")
                    Text(hasHome ? "Clear at home, frosted everywhere else" : "Set your home below first")
                    Image(systemName: "house")
                }
                Toggle(isOn: Binding(get: { mode.everyOpen }, set: { mode.everyOpen = $0 })) {
                    Label("Every time Hope opens", systemImage: "power")
                }
            }
            Section("Two-finger tap in the chat hides everything") {
                Button(hasHome ? "Move home to where I am now" : "Set this place as home", systemImage: "location") {
                    Task { await mode.setHomeHere() }
                }
            }
        } label: {
            Image(systemName: mode.isOn ? "eye.slash.fill" : "eye")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(mode.isOn ? Color.white : Color.primary)
                .frame(width: 36, height: 36)
                .background(mode.isOn ? ChatColors.outgoing(scheme) : Color.clear, in: Circle())
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        } primaryAction: {
            mode.toggle()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: mode.isOn)
        .accessibilityLabel(mode.isOn ? "Discreet on. Photos and videos hidden" : "Hide photos and videos")
        .accessibilityHint("Touch and hold for auto-on choices")
    }
}

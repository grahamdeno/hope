import SwiftUI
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

    var isOn: Bool {
        didSet {
            defaults.set(isOn, forKey: Key.on)
            // His own tap always wins over what "away from home" did.
            if byAway { byAway = false }
        }
    }
    private var byAway: Bool { didSet { defaults.set(byAway, forKey: Key.byAway) } }
    var everyOpen: Bool { didSet { defaults.set(everyOpen, forKey: Key.everyOpen) } }
    var awayFromHome: Bool { didSet { defaults.set(awayFromHome, forKey: Key.away) } }

    private init() {
        isOn = defaults.bool(forKey: Key.on)
        byAway = defaults.bool(forKey: Key.byAway)
        everyOpen = defaults.bool(forKey: Key.everyOpen)
        awayFromHome = defaults.bool(forKey: Key.away)
        // A fresh start counts as opening Hope.
        apply(DiscreetAuto.leaving(state, everyOpen: everyOpen, awayFromHome: awayFromHome))
    }

    private var state: DiscreetAuto.State { DiscreetAuto.State(isOn: isOn, byAway: byAway) }

    private func apply(_ new: DiscreetAuto.State) {
        guard new != state else { return }
        isOn = new.isOn
        byAway = new.byAway
    }

    func toggle() { isOn.toggle() }

    /// Hope left the screen: turn on now, so nothing shows for a moment when he comes back.
    func appLeft() {
        apply(DiscreetAuto.leaving(state, everyOpen: everyOpen, awayFromHome: awayFromHome))
    }

    /// Back on screen: if "away from home" turned it on and he's clearly home, turn it off again.
    func appBack() async {
        guard byAway else { return }
        let away = await WorldContextCenter.shared.isAwayFromHome()
        guard byAway else { return }
        apply(DiscreetAuto.back(state, awayNow: away))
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
            Toggle(isOn: Binding(get: { mode.isOn }, set: { mode.isOn = $0 })) {
                Label("Hide photos and videos", systemImage: "eye.slash")
            }
            Section("Turn on by itself") {
                Toggle(isOn: Binding(get: { mode.everyOpen }, set: { mode.everyOpen = $0 })) {
                    Label("Every time Hope opens", systemImage: "power")
                }
                Toggle(isOn: Binding(get: { mode.awayFromHome && hasHome }, set: { mode.awayFromHome = $0 })) {
                    Text("When I'm away from home")
                    Text(hasHome ? "Uses the home spot saved on this phone" : "Save your home spot in What she notices first")
                    Image(systemName: "house")
                }
                .disabled(!hasHome)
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

import Foundation

/// Discreet mode (his request): one tap on the eye in the chat's message box hides every photo, GIF and
/// video in the chat behind frosted glass, new ones too, until he taps it again. These are the rules for
/// the two optional ways it turns on by itself, and for the home zone.
public enum DiscreetAuto {
    /// Inside this distance (metres) of his saved home spot he's home, and the frost comes off.
    /// The spot is rounded to about 100 m, so this keeps a little room on every side.
    public static let homeRadius: Double = 150

    public struct State: Equatable, Sendable {
        public var isOn: Bool
        /// True when the home zone rule turned it on, so it may turn off again at home.
        public var byAway: Bool
        public init(isOn: Bool, byAway: Bool) { self.isOn = isOn; self.byAway = byAway }
    }

    /// Whether a distance from home counts as away.
    public static func isAway(distanceFromHome: Double) -> Bool { distanceFromHome > homeRadius }

    /// As Hope leaves the screen, or starts fresh. It turns on here, not on the way back, so nothing
    /// shows for a moment before it frosts. `awayRule` is the home zone rule with a home spot saved.
    public static func leaving(_ state: State, everyOpen: Bool, awayRule: Bool) -> State {
        if state.isOn { return state }
        if everyOpen { return State(isOn: true, byAway: false) }
        if awayRule { return State(isOn: true, byAway: true) }
        return state
    }

    /// Back on screen, or a periodic location check while Hope is open. `awayNow` is nil when Hope can't
    /// tell (no home spot or no location): nothing changes. A clear "at home" turns off only what the home
    /// zone rule turned on; his own tap is never undone. Away, it turns on unless he turned it off by hand
    /// since Hope opened (`heldOff`).
    public static func check(_ state: State, awayRule: Bool, awayNow: Bool?, heldOff: Bool) -> State {
        guard awayRule, let awayNow else { return state }
        if !awayNow { return state.byAway ? State(isOn: false, byAway: false) : state }
        if !state.isOn && !heldOff { return State(isOn: true, byAway: true) }
        return state
    }
}

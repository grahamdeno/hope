import Foundation

/// Discreet mode (his request): one tap on the eye in the chat's message box hides every photo, GIF and
/// video in the chat behind frosted glass, new ones too, until he taps it again. These are the rules for
/// the two optional ways it turns on by itself.
public enum DiscreetAuto {
    public struct State: Equatable, Sendable {
        public var isOn: Bool
        /// True when "away from home" turned it on as Hope left, so it may turn off again at home.
        public var byAway: Bool
        public init(isOn: Bool, byAway: Bool) { self.isOn = isOn; self.byAway = byAway }
    }

    /// As Hope leaves the screen, or starts fresh. It turns on here, not on the way back, so nothing
    /// shows for a moment before it frosts.
    public static func leaving(_ state: State, everyOpen: Bool, awayFromHome: Bool) -> State {
        if state.isOn { return state }
        if everyOpen { return State(isOn: true, byAway: false) }
        if awayFromHome { return State(isOn: true, byAway: true) }
        return state
    }

    /// Back on screen. `awayNow` is nil when Hope can't tell (no home spot or no location): it stays
    /// hidden. Only a clear "at home" turns off what "away from home" turned on; his own tap is never undone.
    public static func back(_ state: State, awayNow: Bool?) -> State {
        guard state.byAway else { return state }
        if awayNow == false { return State(isOn: false, byAway: false) }
        return State(isOn: state.isOn, byAway: false)
    }
}

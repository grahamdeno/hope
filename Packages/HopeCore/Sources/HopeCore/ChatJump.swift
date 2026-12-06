import Foundation

/// The chat's round "back to the latest message" button: when it shows, how big it is, and
/// whether a jump has landed. Pure rules so they can be tested; the view only reads them.
public enum ChatJump {
    /// The round glass button as drawn.
    public static let visualSize: Double = 44
    /// What a finger can hit: larger than the drawn circle (Apple's minimum is 44 pt).
    public static let hitSize: Double = 64
    /// Within this many points of the end the newest message counts as on screen.
    public static let hideWithin: Double = 120
    /// The button comes back only past this, so it doesn't flicker at the edge.
    public static let showBeyond: Double = 240

    /// Points left to scroll before the end of the chat (0 or less = at the end).
    public static func distanceFromBottom(visibleMaxY: Double, contentHeight: Double) -> Double {
        contentHeight - visibleMaxY
    }

    /// Whether the newest message counts as on screen, with a gap between the hide and show
    /// lines so a small bounce near the end never toggles the button.
    public static func isNearBottom(distance: Double, wasNear: Bool) -> Bool {
        wasNear ? distance <= showBeyond : distance <= hideWithin
    }

    /// After a jump, whether another (unanimated) pass is needed: lazy rows above the end can
    /// change height as they load, so the first scroll may stop short.
    public static func needsSecondPass(distance: Double) -> Bool {
        distance > 1
    }
}

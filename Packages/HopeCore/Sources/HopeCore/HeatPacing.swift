import Foundation

/// Heat-aware pacing for pictures drawn while he is using Hope.
///
/// A picture is the heaviest work Hope does. Starting one on a phone that is already hot makes it
/// hotter, and iOS slows the Neural Engine down anyway. So a picture waits while iOS reports the
/// phone as seriously hot or worse, and starts once it is back to fair or cooler. It waits at most
/// `maxWait`, then starts anyway, so a picture is never stuck. Night mode keeps its own pause rules.
public enum HeatPacing {
    /// The longest a picture waits for the phone to cool.
    public static let maxWait: TimeInterval = 20 * 60
    /// How often the heat is checked while waiting.
    public static let checkEvery: TimeInterval = 10

    /// Whether a picture should wait before it loads the photo model.
    public static func shouldWait(_ heat: ModelUpdates.Heat) -> Bool {
        heat >= .serious
    }

    /// Whether to keep waiting after `waited` seconds at `heat`.
    public static func keepWaiting(_ heat: ModelUpdates.Heat, waited: TimeInterval) -> Bool {
        shouldWait(heat) && waited < maxWait
    }
}

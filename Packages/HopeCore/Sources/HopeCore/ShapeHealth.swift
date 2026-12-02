import Foundation

/// Whether each portrait or landscape pack has finished a picture on this phone (build 30, image-hang fix).
///
/// A shape pack brings its own UNet and VAE decoder. If a picture with a pack stalls after its last
/// step (while the decoder finishes the picture), that pack is set aside for its model kind and
/// photos fall back to square. Settings offers Try again, which clears it. Automatic shape only uses
/// a pack after it has finished one picture; until then photos stay square unless he asks for a
/// shape (in his words, or by picking Portrait or Landscape in Settings).
///
/// Pure data. The app saves it in UserDefaults. Square is always allowed.
public struct ShapeHealth: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Installed, no finished picture yet.
        case untested
        /// At least one picture finished with this pack.
        case proven
        /// A picture stalled after its last step with this pack. Square is used until Try again.
        case stalled
    }

    public private(set) var states: [String: State] = [:]

    public init() {}

    public static func key(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) -> String { kind.rawValue + "-" + shape.rawValue }

    public func state(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) -> State {
        if shape == .square { return .proven }
        return states[Self.key(kind, shape)] ?? .untested
    }

    /// A picture finished with this pack.
    public mutating func succeeded(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) {
        guard shape != .square else { return }
        states[Self.key(kind, shape)] = .proven
    }

    /// A picture stalled after its last step with this pack. Square never stalls this way here.
    public mutating func stalled(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) {
        guard shape != .square else { return }
        states[Self.key(kind, shape)] = .stalled
    }

    /// Settings > Photo shape > Try again: the pack is untested again.
    public mutating func reset(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) {
        states[Self.key(kind, shape)] = nil
    }

    /// Whether a picture may use `shape` with `kind`. `explicit` is his own ask (his words or a fixed
    /// Settings pick); an untested pack is used only then. A stalled pack is never used.
    public func allows(_ kind: ImageModelSpec.Kind, _ shape: ImageShape, explicit: Bool) -> Bool {
        switch state(kind, shape) {
        case .proven: true
        case .untested: explicit
        case .stalled: false
        }
    }

    /// The shape to draw: `wanted` when it is installed and allowed, otherwise square.
    public func pick(_ wanted: ImageShape, explicit: Bool, kind: ImageModelSpec.Kind, available: [ImageShape]) -> ImageShape {
        guard available.contains(wanted), allows(kind, wanted, explicit: explicit) else { return .square }
        return wanted
    }

    public static func decode(_ data: Data?) -> ShapeHealth {
        guard let data, let health = try? JSONDecoder().decode(ShapeHealth.self, from: data) else { return ShapeHealth() }
        return health
    }

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
}

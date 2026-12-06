import Foundation

/// The video call's slideshow (Graham, 2026-12-06): pictures already on the phone, never a new render.
public enum CallSlides {
    /// Where the pictures come from.
    public enum Source: String, CaseIterable, Sendable {
        /// Pictures of her he brought in himself (his own album inside Hope), not her chat photos.
        case her
        /// Her photos from the chat.
        case moments
        /// Her photos he hearted, or whose scene reads as intimate.
        case nsfw
        /// What he saved to Found: photos, and videos played without sound.
        case found

        public var title: String {
            switch self {
            case .her: "Her"
            case .moments: "Moments"
            case .nsfw: "NSFW"
            case .found: "Found"
            }
        }
    }

    /// Seconds each photo stays before the next one fades in.
    public static let photoSeconds: Double = 7
    /// The crossfade between photos.
    public static let fadeSeconds: Double = 1.2
    /// A vertical flick at least this long (points) moves one picture.
    public static let flickDistance: Double = 60

    /// True when a photo's scene or request reads as intimate (same short word list the chat's family
    /// rule uses). Hearted photos count for NSFW too.
    public static func looksIntimate(_ texts: [String?]) -> Bool {
        let lower = " " + texts.compactMap { $0 }.joined(separator: " ").lowercased()
            .replacingOccurrences(of: "[^a-z ]", with: " ", options: .regularExpression) + " "
        return ChildrenGuard.containsAny(lower, ChildrenGuard.sexualTerms)
    }

    /// Which way a finger's lift moves the slideshow: up = next, down = previous, else stay.
    public static func step(translation: Double, predicted: Double) -> Int {
        let distance = abs(predicted) > abs(translation) ? predicted : translation
        guard abs(translation) >= flickDistance * 0.4, abs(distance) >= flickDistance else { return 0 }
        return distance < 0 ? 1 : -1
    }

    /// The pause lock in the lower right corner (like the Voice Memos lock): a circle `radius` points
    /// wide, `inset` from the right and bottom edges of a `width` by `height` screen.
    public static let lockRadius: Double = 38
    public static let lockInset: Double = 34

    public static func lockCenter(width: Double, height: Double) -> (x: Double, y: Double) {
        (width - lockInset - lockRadius, height - lockInset - lockRadius - 120)
    }

    public static func isOverLock(x: Double, y: Double, width: Double, height: Double) -> Bool {
        let center = lockCenter(width: width, height: height)
        let dx = x - center.x, dy = y - center.y
        // A little bigger than the drawn circle, so a thumb finds it easily.
        return dx * dx + dy * dy <= (lockRadius * 1.4) * (lockRadius * 1.4)
    }

    /// What the slideshow may do at this heat: everything, photos only (no video), or hold still.
    public enum HeatMode: Equatable, Sendable { case full, photosOnly, still }

    public static func heatMode(_ heat: ModelUpdates.Heat) -> HeatMode {
        switch heat {
        case .nominal, .fair: .full
        case .serious: .photosOnly
        case .critical: .still
        }
    }

    /// Next index, wrapping around.
    public static func wrap(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index % count) + count) % count
    }
}

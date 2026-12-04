import Foundation

/// One choice for where a caption goes: in a band above the photo, on it (top, middle, bottom), or
/// in a band below. Replaces the separate placement and position rows, and maps a drag on the photo.
public enum CaptionSpot: String, CaseIterable, Sendable {
    case above, top, middle, bottom, below

    public var label: String {
        switch self {
        case .above: "Above"
        case .top: "Top"
        case .middle: "Middle"
        case .bottom: "Bottom"
        case .below: "Below"
        }
    }

    public init(placement: CaptionLayout.Placement, position: CaptionOverlay.Position) {
        switch placement {
        case .above: self = .above
        case .below: self = .below
        case .onPhoto:
            switch position {
            case .top: self = .top
            case .middle: self = .middle
            case .bottom: self = .bottom
            }
        }
    }

    public var placement: CaptionLayout.Placement {
        switch self {
        case .above: .above
        case .below: .below
        default: .onPhoto
        }
    }

    /// The on-photo position; nil for a band, which keeps whatever position was set.
    public var position: CaptionOverlay.Position? {
        switch self {
        case .top: .top
        case .middle: .middle
        case .bottom: .bottom
        case .above, .below: nil
        }
    }

    /// Where a finger is on the photo, 0 at the top edge and 1 at the bottom: the outer tenth on
    /// each side means a band, the rest is split in thirds.
    public static func forDrag(fraction: Double) -> CaptionSpot {
        switch fraction {
        case ..<0.1: .above
        case ..<0.4: .top
        case ..<0.7: .middle
        case ..<0.9: .bottom
        default: .below
        }
    }

    /// Where the guide label sits while dragging, as a fraction of the photo's height.
    public var guideFraction: Double {
        switch self {
        case .above: 0.03
        case .top: 0.2
        case .middle: 0.5
        case .bottom: 0.8
        case .below: 0.95
        }
    }
}

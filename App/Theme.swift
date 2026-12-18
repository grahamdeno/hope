import SwiftUI

/// Hope's design tokens (design review R4 and R5): the few colors, corner radii and spacings every
/// screen draws from. New code uses these names, never a literal; older screens move over in slices.
enum Theme {
    // MARK: Accent (one brand color, in two strengths)

    /// Plum, for filled controls with white on top: Send, the armed camera, primary buttons.
    /// White on it is about 6:1.
    static let accent = Color(red: 142.0 / 255, green: 69.0 / 255, blue: 133.0 / 255)
    /// A lighter plum for icons, progress, links and small text on the dark app, where plum itself is
    /// too dim. The asset catalog's AccentColor is this color, so system controls follow.
    static let accentTint = Color(red: 208.0 / 255, green: 138.0 / 255, blue: 200.0 / 255)
    /// His chat bubble: plum with a gentle top-to-bottom gradient.
    static let bubbleOutgoing = LinearGradient(colors: [Color(red: 155.0 / 255, green: 77.0 / 255, blue: 146.0 / 255),
                                                        Color(red: 123.0 / 255, green: 63.0 / 255, blue: 140.0 / 255)],
                                               startPoint: .top, endPoint: .bottom)
    /// Her chat bubble on the dark chat.
    static let bubbleIncoming = Color(red: 38.0 / 255, green: 38.0 / 255, blue: 42.0 / 255)
    /// Hearts. Red also stays for destructive actions, orange for warm or paused, green for ready.
    static let heart = Color.red

    // MARK: Surfaces (the app is dark only)
    // HopeApp forces `.preferredColorScheme(.dark)`, so there are no light values. A light theme would be
    // a design decision of its own, not a branch added here and there.

    /// The reader and other full-page backgrounds.
    static let surfaceBase = Color(white: 0.06)
    /// Chips, notes, tiles and placeholders that sit on black.
    static let surfaceRaised = Color(white: 0.12)
    /// Undo bars and other toasts that float over content.
    static let surfaceToast = Color(white: 0.16)

    // MARK: Text on glass

    static let textSecondaryOnGlass = Color.white.opacity(0.70)
    static let textTertiaryOnGlass = Color.white.opacity(0.50)
    /// The hairline around glass fields and cards.
    static let strokeGlass = Color.white.opacity(0.12)

    // MARK: Corner radius

    enum Radius {
        static let thumb: CGFloat = 8
        static let tile: CGFloat = 12
        static let bubble: CGFloat = 18
        static let large: CGFloat = 26
        static let sheet: CGFloat = 28
    }

    // MARK: Spacing

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }
}

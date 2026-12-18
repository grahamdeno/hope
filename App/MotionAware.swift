import SwiftUI

/// Reduce Motion (review 2, N17): a slide or scale becomes a plain fade when the setting is on.
struct CalmTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let full: AnyTransition

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .opacity : full)
    }
}

extension View {
    /// `.transition(full)`, or a fade when Reduce Motion is on.
    func calmTransition(_ full: AnyTransition) -> some View {
        modifier(CalmTransition(full: full))
    }
}

/// An animation that is dropped when Reduce Motion is on, so a scroll jumps instead of gliding.
enum Motion {
    static func scroll(_ animation: Animation, reduce: Bool) -> Animation? { reduce ? nil : animation }
}

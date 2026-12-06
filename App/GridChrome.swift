import SwiftUI

/// The Photos-app look shared by her photos, Found, her bookshelf and comics (his request): an edge-to-edge
/// grid with hairline gaps, the glass header blurring over what scrolls under it, and a floating glass bar at
/// the bottom with the count and a round filter button.
enum GridLayout {
    /// The hairline between tiles.
    static let gap: CGFloat = 1.5
    /// Three square tiles across.
    static let three = Array(repeating: GridItem(.flexible(), spacing: gap), count: 3)
}

/// The floating bar: the count in a glass capsule in the middle, the filter button round on the right.
struct GridCountBar<Filters: View>: View {
    let text: String
    /// True while a filter (other than everything) is on: the button fills in.
    var filtered = false
    /// An optional round button on the left (the GIF library's + New GIF).
    var leading: GridBarAction? = nil
    @ViewBuilder var filters: () -> Filters

    var body: some View {
        ZStack {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .modifier(GlassField(cornerRadius: 22))
            HStack {
                if let leading {
                    Button(action: leading.action) {
                        Image(systemName: leading.symbol)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 46, height: 46)
                            .modifier(GlassField(cornerRadius: 23))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(leading.title)
                }
                Spacer()
                Menu {
                    filters()
                } label: {
                    Image(systemName: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(filtered ? Color.accentColor : Color.primary)
                        .frame(width: 46, height: 46)
                        .modifier(GlassField(cornerRadius: 23))
                }
                .accessibilityLabel("Filter")
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }
}

/// A round button for the floating bar.
struct GridBarAction {
    let title: String
    let symbol: String
    let action: () -> Void
}

/// The header blurs over the grid as it scrolls under it (iOS 26's soft scroll edge; the bar's own material
/// before that).
struct GridScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content.toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        }
    }
}

/// A small dark badge in a tile's corner (GIF, 0:42, a heart, a mute mark).
struct TileBadge: View {
    var text: String? = nil
    var symbol: String? = nil
    var tint: Color = .white

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).foregroundStyle(tint) }
            if let text { Text(text).monospacedDigit() }
        }
        .font(.caption2.bold())
        .foregroundStyle(.white)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(.black.opacity(0.55), in: .rect(cornerRadius: 4))
        .accessibilityHidden(true)
    }
}

/// The selection mark in a tile's corner while Select is on.
struct TilePickMark: View {
    let picked: Bool

    var body: some View {
        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .symbolRenderingMode(.palette)
            .foregroundStyle(picked ? Color.white : Color.white, picked ? Color.accentColor : Color.black.opacity(0.25))
            .shadow(radius: 1)
            .padding(6)
    }
}

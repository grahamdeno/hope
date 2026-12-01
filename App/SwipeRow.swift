import SwiftUI

/// Swipe left on a chat message to reveal Regenerate (hers) and Delete; a full swipe deletes at once.
/// Works inside the chat's ScrollView: only a mostly horizontal drag moves the row.
struct SwipeRow<Content: View>: View {
    var onRegenerate: (() -> Void)?
    let onDelete: () -> Void
    let content: Content

    init(onRegenerate: (() -> Void)?, onDelete: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.onRegenerate = onRegenerate
        self.onDelete = onDelete
        self.content = content()
    }

    @State private var offset: CGFloat = 0
    @State private var settled: CGFloat = 0
    @State private var width: CGFloat = 320
    @State private var horizontal: Bool?

    private let buttonWidth: CGFloat = 76
    private var revealWidth: CGFloat { onRegenerate == nil ? buttonWidth : buttonWidth * 2 }

    var body: some View {
        content
            .offset(x: offset)
            .background(alignment: .trailing) {
                if offset < 0 {
                    HStack(spacing: 0) {
                        if let onRegenerate {
                            action("Regenerate", "arrow.clockwise", .blue) { close(); onRegenerate() }
                        }
                        action("Delete", "trash", .red) { close(); onDelete() }
                    }
                    .frame(width: max(revealWidth, -offset), alignment: .trailing)
                    .clipShape(.rect(cornerRadius: 12))
                    .opacity(min(1, Double(-offset / 40)))
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .simultaneousGesture(drag)
            .accessibilityActions {
                if let onRegenerate { Button("Regenerate", action: onRegenerate) }
                Button("Delete", action: onDelete)
            }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 18)
            .onChanged { value in
                if horizontal == nil {
                    horizontal = Swift.abs(value.translation.width) > Swift.abs(value.translation.height) * 1.4
                }
                guard horizontal == true else { return }
                offset = min(0, settled + value.translation.width)
            }
            .onEnded { value in
                defer { horizontal = nil }
                guard horizontal == true else { return }
                let travelled = -(settled + value.predictedEndTranslation.width)
                if -offset > width * 0.6 || travelled > width * 0.9 {
                    // Full swipe: delete immediately (Undo is offered).
                    withAnimation(.easeOut(duration: 0.18)) { offset = -width }
                    onDelete()
                } else if -offset > revealWidth / 2 {
                    withAnimation(.spring(duration: 0.25)) { offset = -revealWidth }
                    settled = -revealWidth
                } else {
                    close()
                }
            }
    }

    private func close() {
        withAnimation(.spring(duration: 0.25)) { offset = 0 }
        settled = 0
    }

    private func action(_ title: String, _ icon: String, _ color: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                Text(title).font(.caption2)
            }
            .foregroundStyle(.white)
            .frame(width: buttonWidth)
            .frame(maxHeight: .infinity)
            .background(color)
        }
        .buttonStyle(.plain)
    }
}

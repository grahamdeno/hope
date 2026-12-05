import SwiftUI
import UIKit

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
            // A UIKit pan that only begins on a sideways swipe. The SwiftUI DragGesture this used
            // (simultaneous, on every row) made iOS 18+ hold the chat's scroll: the chat sometimes
            // stopped scrolling or answering until Hope was closed.
            .gesture(SidewaysPan(onChange: dragChanged, onEnd: dragEnded))
            .accessibilityActions {
                if let onRegenerate { Button("Regenerate", action: onRegenerate) }
                Button("Delete", action: onDelete)
            }
    }

    private func dragChanged(_ dx: CGFloat) {
        offset = min(0, settled + dx)
    }

    /// `predicted` is nil when the swipe was cancelled (a call, a scroll taking over): the row closes.
    private func dragEnded(_ predicted: CGFloat?) {
        guard let predicted else { close(); return }
        let travelled = -(settled + predicted)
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

/// A pan that begins only when the finger moves mostly sideways, so an up or down drag is left
/// entirely to the chat's scroll view (it never competes for it).
struct SidewaysPan: UIGestureRecognizerRepresentable {
    var onChange: (CGFloat) -> Void
    var onEnd: (CGFloat?) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let dx = pan.translation(in: pan.view).x
        switch pan.state {
        case .changed:
            onChange(dx)
        case .ended:
            // Where the swipe would come to rest, like SwiftUI's predictedEndTranslation.
            onEnd(dx + pan.velocity(in: pan.view).x * 0.2)
        case .cancelled, .failed:
            onEnd(nil)
        default:
            break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.4
        }
    }
}

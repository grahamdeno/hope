import SwiftUI
import UIKit

/// An image opened full screen from the chat: one of hers, or one he attached.
struct ViewedImage: Identifiable, Equatable {
    let url: URL
    /// Her photo message (for "Keep this look"); nil for his own photos.
    var messageID: UUID?
    var id: URL { url }
}

private struct OpenImageKey: EnvironmentKey {
    static let defaultValue: @MainActor (ViewedImage) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Opens an image in the full-screen viewer.
    var openImage: @MainActor (ViewedImage) -> Void {
        get { self[OpenImageKey.self] }
        set { self[OpenImageKey.self] = newValue }
    }
}

/// Full-screen viewer: black background, pinch and double-tap to zoom, drag to pan, swipe down or
/// X to close. There is deliberately no share sheet and no Save to Photos: images never leave Hope.
struct ImageViewer: View {
    let image: UIImage
    /// Shown for her photos when the photo has a seed.
    var onKeepLook: (() -> Void)?
    let onClose: () -> Void

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var dismissDrag: CGFloat = 0
    @State private var kept = false

    private let maxScale: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                    .opacity(1 - min(0.6, Swift.abs(dismissDrag) / 400))
                    .ignoresSafeArea()
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(scale)
                    .offset(x: offset.width, y: offset.height + dismissDrag)
                    .gesture(magnify(in: geo.size).simultaneously(with: drag(in: geo.size)))
                    .onTapGesture(count: 2) { doubleTap() }
                    .accessibilityLabel("Photo")
                    .accessibilityAddTraits(.isImage)
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(12)
                    .background(.white.opacity(0.15), in: .circle)
            }
            .accessibilityLabel("Close")
            .padding()
        }
        .overlay(alignment: .bottom) {
            if let onKeepLook {
                Button {
                    onKeepLook()
                    kept = true
                } label: {
                    Label(kept ? "Look kept" : "Keep this look",
                          systemImage: kept ? "checkmark.circle.fill" : "person.crop.circle.badge.checkmark")
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(.white.opacity(0.15), in: .capsule)
                        .foregroundStyle(.white)
                }
                .disabled(kept)
                .padding(.bottom, 28)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    private func magnify(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                scale = min(maxScale, max(1, lastScale * value.magnification))
            }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1.01 { reset() } else { clampOffset(in: size) }
            }
    }

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if scale > 1.01 {
                    offset = CGSize(width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height)
                } else {
                    dismissDrag = max(0, value.translation.height)
                }
            }
            .onEnded { value in
                if scale > 1.01 {
                    clampOffset(in: size)
                } else if value.translation.height > 120 || value.predictedEndTranslation.height > 300 {
                    onClose()
                } else {
                    withAnimation(.spring(duration: 0.25)) { dismissDrag = 0 }
                }
            }
    }

    private func doubleTap() {
        withAnimation(.spring(duration: 0.3)) {
            if scale > 1.01 {
                reset()
            } else {
                scale = 2.5
                lastScale = 2.5
            }
        }
    }

    private func reset() {
        withAnimation(.spring(duration: 0.25)) {
            scale = 1
            lastScale = 1
            offset = .zero
            lastOffset = .zero
        }
    }

    /// Keeps the zoomed image from being panned off screen.
    private func clampOffset(in size: CGSize) {
        let limitX = size.width * (scale - 1) / 2
        let limitY = size.height * (scale - 1) / 2
        withAnimation(.spring(duration: 0.25)) {
            offset = CGSize(width: min(limitX, max(-limitX, offset.width)),
                            height: min(limitY, max(-limitY, offset.height)))
        }
        lastOffset = offset
    }
}

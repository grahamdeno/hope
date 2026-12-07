import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// What the composer needs to let Graham attach a photo.
struct AttachControls {
    var pendingPhoto: Binding<Data?>
    var visionState: ModelStore.State
    var visionSizeText: String
    var onNeedVision: () -> Void
}

/// Photos, camera and paste. Photos are handed to the chat; nothing is saved to the photo library.
struct AttachTray: View {
    @Binding var pendingPhoto: Data?
    var onDone: () -> Void
    @State private var item: PhotosPickerItem?
    @State private var showCamera = false

    var body: some View {
        HStack(spacing: 18) {
            PhotosPicker(selection: $item, matching: .images) {
                Label("Photos", systemImage: "photo.on.rectangle")
            }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { showCamera = true } label: {
                    Label("Camera", systemImage: "camera")
                }
            }
            ClipboardImageButton { data in pendingPhoto = data; onDone() }
            .buttonBorderShape(.capsule)
        }
        .font(.subheadline)
        .labelStyle(.titleAndIcon)
        .padding(.horizontal)
        .padding(.top, 6)
        .onChange(of: item) {
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    pendingPhoto = data
                    onDone()
                }
                self.item = nil
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { data in
                showCamera = false
                if let data { pendingPhoto = data; onDone() }
            }
            .ignoresSafeArea()
        }
    }
}

/// The system camera. The shot comes straight back to Hope and is not saved to Photos.
struct CameraPicker: UIViewControllerRepresentable {
    let onFinish: (Data?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (Data?) -> Void
        init(onFinish: @escaping (Data?) -> Void) { self.onFinish = onFinish }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let image = info[.originalImage] as? UIImage
            onFinish(image?.jpegData(compressionQuality: 0.9))
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onFinish(nil)
        }
    }
}

/// The photo waiting to be sent, above the text field.
struct PendingPhotoView: View {
    let data: Data
    let onRemove: () -> Void

    var body: some View {
        HStack {
            if let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 64, height: 64)
                    .clipShape(.rect(cornerRadius: 10))
                    .overlay(alignment: .topTrailing) {
                        Button(action: onRemove) {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .offset(x: 6, y: -6)
                        .accessibilityLabel("Remove photo")
                    }
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.top, 6)
    }
}

/// A photo he sent, shown small in the chat. Read from the app's own protected folder.
struct AttachmentThumb: View {
    let url: URL
    @Environment(\.openImage) private var openImage

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            if let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 200, maxHeight: 240)
                    .clipShape(.rect(cornerRadius: 16))
                    .contentShape(.rect(cornerRadius: 16))
                    .onTapGesture { openImage(ViewedImage(url: url)) }
                    .discreet(cornerRadius: 16)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Opens the photo full screen")
            }
        }
    }
}


/// Paste a photo from the clipboard. SwiftUI's PasteButton stayed greyed out inside our menus and
/// forms, so this checks UIPasteboard.hasImages itself (which doesn't trigger the paste prompt) and
/// refreshes whenever the clipboard changes or the app comes back to the front.
struct ClipboardImageButton: View {
    var iconOnly = false
    let onPaste: (Data) -> Void
    @State private var hasImage = UIPasteboard.general.hasImages
    @State private var failed = false

    var body: some View {
        Button {
            guard let image = UIPasteboard.general.image,
                  let data = image.jpegData(compressionQuality: 0.95)
            else { failed = true; refresh(); return }
            onPaste(data)
        } label: {
            if iconOnly {
                Label("Paste", systemImage: "doc.on.clipboard").labelStyle(.iconOnly)
            } else {
                Label("Paste", systemImage: "doc.on.clipboard")
            }
        }
        .disabled(!hasImage)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in refresh() }
        .alert("Nothing to paste", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Copy a photo first, then tap Paste.")
        }
    }

    private func refresh() { hasImage = UIPasteboard.general.hasImages }
}

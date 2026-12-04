import SwiftUI
import UniformTypeIdentifiers

/// The first-launch screen: one button that downloads the model once.
struct DownloadView: View {
    @Environment(ModelStore.self) private var modelStore
    @State private var importing = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "heart.fill")
                .font(.system(size: 56))
                .foregroundStyle(.pink)
            switch current {
            case .missing, .ready:
                Button {
                    if modelStore.state == .ready { modelStore.startImageDownload() } else { modelStore.startDownload() }
                } label: {
                    Text(Copy.downloadButton)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)
            case .downloading(let fraction):
                VStack(spacing: 12) {
                    ProgressView(value: fraction)
                        .tint(.pink)
                    Text("\(stepLabel) \(Int(fraction * 100))%. It picks up where it left off if it's interrupted.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            case .checking:
                ProgressView("Checking the file…")
            case .failed(let message):
                VStack(spacing: 12) {
                    Text(message)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    Button("Try again") {
                        if modelStore.state == .ready { modelStore.retryImage() } else { modelStore.retry() }
                    }
                        .buttonStyle(.borderedProminent)
                        .tint(.pink)
                }
            }
            if modelStore.state == .ready, modelStore.canUseSDXL, !PrivateModelToken.isSaved, modelStore.imageState != .ready {
                Form { PrivateModelSection() }
                    .frame(maxHeight: 360)
            }
            Spacer()
            if modelStore.state != .ready {
                Button("Import a model from Files") { importing = true }
                    .font(.footnote)
                    .disabled(isBusy)
            }
        }
        .padding(32)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { result in
            if case .success(let url) = result {
                Task { await modelStore.importFromFiles(url) }
            }
        }
    }

    /// The chat model first, then the photo model. On a phone that uses the private model, the
    /// photo step is that install, not a public photo model.
    private var current: ModelStore.State {
        if modelStore.state != .ready { return modelStore.state }
        switch modelStore.privateInstall {
        case .working(_, let fraction):
            return .downloading(fraction)
        case .failed(let why):
            return modelStore.imageState == .ready ? modelStore.imageState : .failed(why)
        case .installed, nil:
            return modelStore.imageState
        }
    }

    private var stepLabel: String {
        modelStore.state == .ready ? "Step 2 of 2, her photos:" : "Step 1 of 2, her voice:"
    }

    private var isBusy: Bool {
        switch current {
        case .downloading, .checking: true
        default: false
        }
    }
}

enum Copy {
    static let downloadButton = "Download her (about 5 GB, Wi-Fi)"
}

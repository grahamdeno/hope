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
            switch modelStore.state {
            case .missing, .ready:
                Button {
                    modelStore.startDownload()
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
                    Text("\(Int(fraction * 100))% · keep Hope open or nearby; it picks up where it left off.")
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
                    Button("Try again") { modelStore.retry() }
                        .buttonStyle(.borderedProminent)
                        .tint(.pink)
                }
            }
            Spacer()
            Button("Import a model from Files") { importing = true }
                .font(.footnote)
                .disabled(isBusy)
        }
        .padding(32)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { result in
            if case .success(let url) = result {
                Task { await modelStore.importFromFiles(url) }
            }
        }
    }

    private var isBusy: Bool {
        switch modelStore.state {
        case .downloading, .checking: true
        default: false
        }
    }
}

enum Copy {
    static let downloadButton = "Download her (about 5 GB, Wi-Fi)"
}

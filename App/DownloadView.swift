import SwiftUI
import UniformTypeIdentifiers

/// The first-launch screen (design review R2): the app icon's sunrise as still artwork, what Hope is in
/// one line, one button that downloads the model once, and an honest line about the wait.
struct DownloadView: View {
    @Environment(ModelStore.self) private var modelStore
    @State private var importing = false
    @State private var showOptions = false

    /// Plum, the chat's own color (his bubbles and Send).
    private var plum: Color { ChatColors.outgoing(.dark) }
    /// A lighter plum for small text and progress on black.
    private var plumTint: Color { Color(red: 208.0 / 255, green: 138.0 / 255, blue: 200.0 / 255) }

    var body: some View {
        VStack(spacing: 0) {
            SunriseHeader()
                .frame(maxWidth: .infinity)
                .frame(height: 300)
                .accessibilityHidden(true)
            VStack(spacing: 12) {
                Text("Hope")
                    .font(.largeTitle.bold())
                Text("She lives on this phone.\nNothing leaves it.")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                Spacer(minLength: 16)
                action
                if modelStore.state != .ready {
                    Button("Other options") { showOptions = true }
                        .font(.footnote)
                        .tint(plumTint)
                        .frame(minHeight: 44)
                        .disabled(isBusy)
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 24)
            .padding(.bottom, 16)
        }
        .ignoresSafeArea(edges: .top)
        .confirmationDialog("Other options", isPresented: $showOptions, titleVisibility: .visible) {
            Button("Import a model from Files") { importing = true }
            Button("Cancel", role: .cancel) {}
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { result in
            if case .success(let url) = result {
                Task { await modelStore.importFromFiles(url) }
            }
        }
    }

    @ViewBuilder
    private var action: some View {
        switch current {
        case .missing, .ready:
            VStack(spacing: 12) {
                Button {
                    if modelStore.state == .ready { modelStore.startImageDownload() } else { modelStore.startDownload() }
                } label: {
                    Text(Copy.downloadButton)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(plum)
                // What comes next and whether it fits (design review 2, N24). Measured, never blocking.
                Text(modelStore.state == .ready ? "Her camera comes next."
                     : "Her mind first, then her camera, on its own.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                if let free = FreeSpace.bytes {
                    Text(FreeSpace.line(free: free))
                        .font(.footnote)
                        .foregroundStyle(free < FreeSpace.needed ? Color.orange : .white.opacity(0.7))
                        .multilineTextAlignment(.center)
                }
                Text("Takes a while on most connections. You can leave; it picks up where it left off.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
            }
        case .downloading(let fraction):
            VStack(alignment: .leading, spacing: 8) {
                Text("\(stepLabel) · \(Int(fraction * 100))%")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                ProgressView(value: fraction)
                    .tint(plumTint)
                Text("You can leave. It picks up where it left off.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        case .checking:
            ProgressView("Checking the download…")
                .tint(plumTint)
        case .failed(let message):
            VStack(spacing: 12) {
                // A plain sentence first; the system's words only behind Details (N24, N5).
                Text(FreeSpace.bytes.map { $0 < FreeSpace.needed } == true
                     ? "The phone is nearly full. Free up some space, then try again."
                     : "The download stopped. Check the connection, then try again.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.85))
                DisclosureGroup("Details") {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.footnote)
                .tint(plumTint)
                Button("Try again") {
                    if modelStore.state == .ready { modelStore.retryImage() } else { modelStore.retry() }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(plum)
            }
        }
    }

    /// The chat model first, then the image model.
    private var current: ModelStore.State {
        modelStore.state == .ready ? modelStore.imageState : modelStore.state
    }

    private var stepLabel: String {
        modelStore.state == .ready ? "Downloading her camera" : "Downloading her mind"
    }

    private var isBusy: Bool {
        switch current {
        case .downloading, .checking: true
        default: false
        }
    }
}

/// The app icon's sunrise (design/app-icon.svg), drawn once as still shapes: the sky, the sun half
/// risen and the ground it rises over. Nothing here animates.
private struct SunriseHeader: View {
    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let horizon = size.height * 0.8
            let sun = min(size.width * 0.42, 170)
            ZStack(alignment: .top) {
                LinearGradient(stops: [
                    .init(color: Color(red: 46.0 / 255, green: 35.0 / 255, blue: 81.0 / 255), location: 0),
                    .init(color: Color(red: 122.0 / 255, green: 62.0 / 255, blue: 110.0 / 255), location: 0.45),
                    .init(color: Color(red: 224.0 / 255, green: 116.0 / 255, blue: 90.0 / 255), location: 0.78),
                    .init(color: Color(red: 246.0 / 255, green: 178.0 / 255, blue: 107.0 / 255), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                Circle()
                    .fill(RadialGradient(colors: [Color(red: 1, green: 251.0 / 255, blue: 234.0 / 255),
                                                  Color(red: 1, green: 227.0 / 255, blue: 163.0 / 255),
                                                  Color(red: 1, green: 192.0 / 255, blue: 110.0 / 255)],
                                         center: .center, startRadius: 0, endRadius: sun / 2))
                    .frame(width: sun, height: sun)
                    .position(x: size.width / 2, y: horizon)
                // The ground, fading to the black of the page below.
                LinearGradient(colors: [Color(red: 90.0 / 255, green: 46.0 / 255, blue: 85.0 / 255), .black],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: size.height - horizon)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .clipped()
        }
    }
}

/// Free space for the first download (N24). Her mind and her camera together need about 6 GB.
enum FreeSpace {
    static let needed: Int64 = 6_000_000_000

    static var bytes: Int64? {
        let values = try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    static func line(free: Int64) -> String {
        let have = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
        if free < needed {
            let short = ByteCountFormatter.string(fromByteCount: needed - free, countStyle: .file)
            return "Needs about 6 GB free; this phone has \(have). Free up about \(short) first."
        }
        return "Needs about 6 GB free; this phone has \(have)."
    }
}

enum Copy {
    static let downloadButton = "Download (about 5 GB)"
}

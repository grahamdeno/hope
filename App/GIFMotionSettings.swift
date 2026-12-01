import SwiftUI
import HopeCore

/// Settings > GIF motion (build 19): the motion chat GIFs use, and the optional AI video model,
/// downloaded only when he taps Download.
struct GIFMotionSection: View {
    @AppStorage(GIFMotion.defaultsKey) private var motionRaw = GIFMotion.current.rawValue
    @AppStorage(GIFMotion.warpPresetKey) private var presetRaw = MotionWarp.Preset.drip.rawValue
    private var video: VideoMotionModel { VideoMotionModel.shared }

    var body: some View {
        Section {
            Picker("Chat GIFs move with", selection: $motionRaw) {
                ForEach(GIFMotion.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
            }
            if motionRaw == GIFMotion.warp.rawValue {
                Picker("Warp movement", selection: $presetRaw) {
                    ForEach(MotionWarp.Preset.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("AI video model")
                Text(video.statusText).font(.footnote).foregroundStyle(.secondary)
                if case .working(_, let fraction) = video.state { ProgressView(value: fraction) }
                switch video.state {
                case .missing, .failed:
                    Button("Download (about 1.4 GB)") { video.download() }.buttonStyle(.borderless)
                case .working:
                    Button("Stop the download") { video.cancel() }.buttonStyle(.borderless)
                default:
                    EmptyView()
                }
            }
        } header: {
            Text("GIF motion")
        } footer: {
            Text("Current swaps separately drawn frames. Warp moves one picture smoothly (no drawing, quick). In-between fills in frames along the motion. AI video draws real motion with a separate model, on this phone only. The GIF maker can make all of them from the same picture to compare.")
        }
        .onAppear { video.refresh() }
    }
}

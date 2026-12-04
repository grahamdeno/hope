import SwiftUI
import UIKit
import HopeCore

/// Trim for Found videos and GIFs (his request), from the grid's long-press menu and the viewer's
/// menu. A video uses iOS's own trimmer (`UIVideoEditorController`, the Photos scrubber); a GIF keeps
/// a run of its frames, nothing is drawn again. The original stays until he confirms "Replace";
/// the trimmed file then takes its place under the same name, so the chat posts that showed it still
/// find it. Everything stays inside Hope (Application Support/Hope/Images, complete file protection).
enum FoundTrim {
    static func canTrim(_ item: FoundItem) -> Bool {
        switch item.kind {
        case .video: UIVideoEditorController.canEditVideo(atPath: item.url.path)
        case .gif: true
        case .image: false
        }
    }

    /// Puts the trimmed file in place of the original (same name), protected, and drops stale stills.
    @MainActor static func replace(_ item: FoundItem, with trimmed: URL) throws {
        let target = item.url
        _ = try FileManager.default.replaceItemAt(target, withItemAt: trimmed)
        Storage.protect(target)
        StudioThumbCache.forget(item.fileName)
    }
}

/// Opens the right trimmer for the item and asks before the original is replaced.
struct FoundTrimSheet: View {
    let item: FoundItem
    let onDone: () -> Void

    var body: some View {
        switch item.kind {
        case .video:
            VideoTrimFlow(item: item, onDone: onDone)
        default:
            GIFTrimView(item: item, onDone: onDone)
        }
    }
}

/// iOS's trimmer, then "Replace the original?" before anything changes.
private struct VideoTrimFlow: View {
    let item: FoundItem
    let onDone: () -> Void
    @State private var trimmed: URL?
    @State private var failed: String?

    var body: some View {
        VideoEditor(path: item.url.path) { url in
            trimmed = url
        } onCancel: {
            onDone()
        } onFail: { message in
            failed = message
        }
        .ignoresSafeArea()
        .confirmationDialog("Replace the original with the trimmed video?", isPresented: Binding(
            get: { trimmed != nil }, set: { if !$0, trimmed != nil { discard() } }
        ), titleVisibility: .visible) {
            Button("Replace") {
                if let trimmed { try? FoundTrim.replace(item, with: trimmed) }
                trimmed = nil
                onDone()
            }
            Button("Keep the original", role: .cancel) { discard() }
        } message: {
            Text("The trimmed video takes its place everywhere in Hope.")
        }
        .alert("Couldn't trim it", isPresented: Binding(get: { failed != nil }, set: { if !$0 { failed = nil; onDone() } })) {
            Button("OK") { failed = nil; onDone() }
        } message: {
            Text(failed ?? "")
        }
    }

    private func discard() {
        if let trimmed { try? FileManager.default.removeItem(at: trimmed) }
        trimmed = nil
        onDone()
    }
}

/// `UIVideoEditorController` (the trimmer Photos uses). Its result is a temporary file inside the app.
private struct VideoEditor: UIViewControllerRepresentable {
    let path: String
    let onSave: (URL) -> Void
    let onCancel: () -> Void
    let onFail: (String) -> Void

    func makeUIViewController(context: Context) -> UIVideoEditorController {
        let editor = UIVideoEditorController()
        editor.videoPath = path
        editor.videoQuality = .typeHigh
        editor.videoMaximumDuration = 0
        editor.delegate = context.coordinator
        return editor
    }

    func updateUIViewController(_ controller: UIVideoEditorController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIVideoEditorControllerDelegate, UINavigationControllerDelegate {
        let parent: VideoEditor
        private var finished = false
        init(_ parent: VideoEditor) { self.parent = parent }

        func videoEditorController(_ editor: UIVideoEditorController, didSaveEditedVideoToPath editedVideoPath: String) {
            // iOS can call this more than once for one save.
            guard !finished else { return }
            finished = true
            parent.onSave(URL(fileURLWithPath: editedVideoPath))
        }

        func videoEditorControllerDidCancel(_ editor: UIVideoEditorController) {
            parent.onCancel()
        }

        func videoEditorController(_ editor: UIVideoEditorController, didFailWithError error: Error) {
            parent.onFail(error.localizedDescription)
        }
    }
}

/// A GIF: pick the first and last frame to keep (the still shows the frame being set), then Replace.
/// Only the kept frames are written again, with their own timing; nothing is drawn.
private struct GIFTrimView: View {
    let item: FoundItem
    let onDone: () -> Void
    @State private var frames: GIFTools.Frames?
    @State private var start: Double = 0
    @State private var end: Double = 0
    @State private var showingEnd = false
    @State private var confirm = false
    @State private var saving = false
    @State private var failed = false

    private var count: Int { frames?.images.count ?? 0 }
    private var range: ClosedRange<Int> { Int(start)...max(Int(start), Int(end)) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let frames, count > 1 {
                    let shown = frames.images[showingEnd ? range.upperBound : range.lowerBound]
                    Image(uiImage: UIImage(cgImage: shown)).resizable().scaledToFit()
                        .frame(maxHeight: 360)
                        .background(Color.black)
                    Text(String(format: "%.1f of %.1f seconds", seconds(range), seconds(0...(count - 1))))
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    VStack(alignment: .leading) {
                        Text("Start").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $start, in: 0...Double(count - 1), step: 1) { editing in if editing { showingEnd = false } }
                            .onChange(of: start) { if end < start { end = start } ; showingEnd = false }
                        Text("End").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $end, in: 0...Double(count - 1), step: 1) { editing in if editing { showingEnd = true } }
                            .onChange(of: end) { if start > end { start = end } ; showingEnd = true }
                    }
                    .padding(.horizontal)
                    Spacer()
                } else if frames != nil {
                    ContentUnavailableView("Nothing to trim", systemImage: "scissors", description: Text("This GIF has only one frame."))
                } else {
                    ProgressView()
                }
            }
            .padding(.top)
            .navigationTitle("Trim GIF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { confirm = true }
                        .disabled(count < 2 || saving || (range.lowerBound == 0 && range.upperBound == count - 1))
                }
            }
            .confirmationDialog("Replace the original with the trimmed GIF?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Replace") { save() }
                Button("Keep the original", role: .cancel) {}
            } message: {
                Text("The trimmed GIF takes its place everywhere in Hope.")
            }
            .alert("Couldn't trim it", isPresented: $failed) {
                Button("OK", action: onDone)
            }
        }
        .task {
            let url = item.url
            let loaded = await Task.detached(priority: .userInitiated) { () -> GIFTools.Frames? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return GIFTools.frames(data)
            }.value
            frames = loaded ?? GIFTools.Frames(images: [], delays: [], loops: 0)
            end = Double(max(0, (loaded?.images.count ?? 1) - 1))
        }
    }

    private func seconds(_ r: ClosedRange<Int>) -> Double {
        guard let frames else { return 0 }
        return r.reduce(0) { $0 + (frames.delays[safe: $1] ?? 0.1) }
    }

    private func save() {
        guard let frames else { return }
        saving = true
        let r = range
        Task { @MainActor in
            let kept = GIFTools.Frames(images: Array(frames.images[r]), delays: Array(frames.delays[r]), loops: frames.loops)
            let data = await Task.detached(priority: .userInitiated) { GIFTools.encode(kept) }.value
            let temp = FileManager.default.temporaryDirectory.appending(path: "trim-\(UUID().uuidString).gif")
            do {
                guard let data else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: temp, options: [.atomic, .completeFileProtection])
                try FoundTrim.replace(item, with: temp)
                saving = false
                onDone()
            } catch {
                try? FileManager.default.removeItem(at: temp)
                saving = false
                failed = true
            }
        }
    }
}

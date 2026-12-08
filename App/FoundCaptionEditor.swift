import SwiftUI
import SwiftData
import AVFoundation
import CoreImage
import UIKit
import HopeCore

/// Captions on a Found video or GIF (his request), opened from the Found viewer's captions button.
/// A full-screen editor like a story editor: the paused frame fills the screen, a tap types right on
/// it, a drag moves the words and a pinch sizes them. A slim row at the bottom holds Style, Sound
/// (videos: its own, none, or her voice reading the words) and Pick from my list, each a small pop-up.
/// Cancel and Save sit at the top. Save makes a NEW captioned copy in Found; the original stays.
/// Only a still frame is shown (no looping preview), no photo or chat model is loaded, and nothing is
/// screened (his rule for what he brings in). Everything stays inside Hope.
struct FoundCaptionSheet: View {
    let item: FoundItem
    /// Called with the new copy's id after a save, or nil when he cancels.
    var onDone: (UUID?) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("foundCaptionStyle") private var styleRaw = CaptionOverlay.Style.outline.rawValue
    /// What the new video sounds like (his request): its own sound, none, or her voice reading the words.
    @AppStorage("foundCaptionSound") private var soundRaw = VideoCaptionBurn.Sound.keep.rawValue
    @State private var caption = ""
    /// Split top and bottom (his request, in Style): the words in two halves, each moved and sized on its own.
    @AppStorage("foundCaptionSplit") private var split = false
    /// One spot, or two (top half, bottom half) when split.
    @State private var spots: [FreeCaption] = [FreeCaption.start]
    @State private var frame: UIImage?
    @State private var loadFailed = false
    /// Each part's words drawn at the still's size, laid over it (made again after each change).
    @State private var overlays: [UIImage?] = []
    /// The part a drag or pinch is moving (top or bottom half when split).
    @State private var activePart = 0
    @State private var editing = false
    @FocusState private var typing: Bool
    /// Live drag and pinch, applied to the overlay until the gesture ends.
    @State private var dragOffset: CGSize = .zero
    @State private var pinch: CGFloat = 1
    @State private var captionList = CaptionListStore.shared
    @State private var pickingFromList = false
    /// 0...1 while the captioned copy is being made.
    @State private var progress: Double?
    @State private var status: String?
    @State private var job: Task<Void, Never>?

    private var words: String { CaptionOverlay.verbatim(caption) }

    /// The words and where each block goes: all of them, or the two halves when split.
    private var parts: [CaptionRenderer.FreePart] {
        guard split else { return [.init(text: words, spot: spots.first ?? .start)] }
        let halves = FreeCaption.split(words)
        let top = spots.first ?? .splitTop
        let bottom = spots.count > 1 ? spots[1] : .splitBottom
        return [.init(text: halves.top, spot: top), .init(text: halves.bottom, spot: bottom)]
    }
    private var style: CaptionOverlay.Style { CaptionOverlay.Style(rawValue: styleRaw) ?? .outline }
    private var voiceReady: Bool { VoiceModelStore.isInstalled }
    private var sound: VideoCaptionBurn.Sound {
        let picked = VideoCaptionBurn.Sound(rawValue: soundRaw) ?? .keep
        return picked == .herVoice && !voiceReady ? .keep : picked
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            canvas
            controls
            if editing { textEntry }
            if progress != nil { savingCover }
        }
        .statusBarHidden()
        .sheet(isPresented: $pickingFromList) {
            NavigationStack {
                CaptionListPicker { picked in
                    caption = picked
                    render()
                }
            }
        }
        .onChange(of: styleRaw) { render() }
        .onChange(of: split) {
            spots = split ? [.splitTop, .splitBottom] : [.start]
            render()
        }
        .onAppear {
            if split { spots = [.splitTop, .splitBottom] }
        }
        .onChange(of: scenePhase) {
            // The video encoder needs the GPU, which iOS doesn't give apps in the background.
            if scenePhase == .background, item.kind == .video { job?.cancel() }
        }
        .task {
            captionList.loadIfNeeded()
            frame = await VideoCaptionBurn.still(of: item.url, video: item.kind == .video, maxSide: 1080)
            loadFailed = frame == nil
            if frame != nil, caption.isEmpty { startEditing() }
        }
    }

    // MARK: The picture and the words on it

    @ViewBuilder private var canvas: some View {
        if let frame {
            GeometryReader { geo in
                let fit = Self.fit(frame.size, in: geo.size)
                ZStack {
                    Image(uiImage: frame).resizable()
                    if !editing {
                        ForEach(overlays.indices, id: \.self) { i in
                            if let overlay = overlays[i], spots.indices.contains(i) {
                                Image(uiImage: overlay).resizable()
                                    .scaleEffect(i == activePart ? pinch : 1,
                                                 anchor: UnitPoint(x: spots[i].centerX, y: spots[i].centerY))
                                    .offset(i == activePart ? dragOffset : .zero)
                            }
                        }
                    }
                }
                .frame(width: fit.width, height: fit.height)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                .contentShape(Rectangle())
                .onTapGesture { startEditing() }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { value in
                            guard progress == nil else { return }
                            if dragOffset == .zero { activePart = part(at: value.startLocation.y / max(1, fit.height)) }
                            dragOffset = value.translation
                        }
                        .onEnded { value in
                            guard progress == nil, spots.indices.contains(activePart) else { return }
                            spots[activePart] = spots[activePart].moved(dx: value.translation.width, dy: value.translation.height,
                                                                        width: fit.width, height: fit.height)
                            dragOffset = .zero
                            render()
                        })
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            guard progress == nil else { return }
                            if pinch == 1 { activePart = part(at: value.startLocation.y / max(1, fit.height)) }
                            pinch = value.magnification
                        }
                        .onEnded { value in
                            guard progress == nil, spots.indices.contains(activePart) else { return }
                            spots[activePart] = spots[activePart].scaled(by: value.magnification)
                            pinch = 1
                            render()
                        })
            }
            .ignoresSafeArea()
        } else if loadFailed {
            Text("This file can't be read.").foregroundStyle(.white.opacity(0.7))
        } else {
            ProgressView().tint(.white)
        }
    }

    /// The still fitted into the screen (whole, centered).
    private static func fit(_ image: CGSize, in box: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0 else { return box }
        let scale = min(box.width / image.width, box.height / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    /// Which block a touch at `fraction` of the height grabs: the nearer half when split.
    private func part(at fraction: CGFloat) -> Int {
        guard split, spots.count > 1 else { return 0 }
        let f = Double(fraction)
        let toTop: Double = Swift.abs(f - spots[0].centerY)
        let toBottom: Double = Swift.abs(f - spots[1].centerY)
        return toTop <= toBottom ? 0 : 1
    }

    private func render() {
        guard let frame else { overlays = []; return }
        overlays = parts.map { part in
            part.text.isEmpty ? nil : CaptionRenderer.free(size: frame.size, parts: [part], style: style, split: split)
        }
    }

    // MARK: Top and bottom bars

    @ViewBuilder private var controls: some View {
        if !editing {
            VStack(spacing: 0) {
                HStack {
                    Button("Cancel") {
                        job?.cancel()
                        onDone(nil)
                    }
                    .buttonStyle(StoryBarButton())
                    Spacer()
                    Button("Save") { save() }
                        .buttonStyle(StoryBarButton(prominent: true))
                        .disabled(words.isEmpty || frame == nil || progress != nil)
                }
                .padding(.horizontal)
                .padding(.top, 8)
                Spacer()
                if let status {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.black.opacity(0.6), in: .capsule)
                        .padding(.bottom, 10)
                } else if words.isEmpty, frame != nil {
                    Text("Tap to add words")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.black.opacity(0.5), in: .capsule)
                        .padding(.bottom, 12)
                        .allowsHitTesting(false)
                } else if frame != nil {
                    Text("Tap to type · drag to move · pinch to resize")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.bottom, 10)
                        .allowsHitTesting(false)
                }
                bottomRow
            }
        }
    }

    private var bottomRow: some View {
        HStack(spacing: 28) {
            Menu {
                Picker("Style", selection: $styleRaw) {
                    ForEach(CaptionOverlay.Style.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Split top and bottom", systemImage: "rectangle.split.1x2", isOn: $split)
            } label: {
                StoryIcon(system: "textformat", title: "Style")
            }
            if item.kind == .video {
                Menu {
                    Picker("Sound", selection: $soundRaw) {
                        Text("Its own sound").tag(VideoCaptionBurn.Sound.keep.rawValue)
                        Text("No sound").tag(VideoCaptionBurn.Sound.off.rawValue)
                        if voiceReady {
                            Text("Her voice reads it").tag(VideoCaptionBurn.Sound.herVoice.rawValue)
                        }
                    }
                    if !voiceReady {
                        Text("Her voice: download it first (her Info page > Her voice)")
                    }
                } label: {
                    StoryIcon(system: soundIcon, title: "Sound")
                }
            }
            Button { pickingFromList = true } label: {
                StoryIcon(system: "list.bullet.rectangle",
                          title: captionList.ready.isEmpty ? "My list" : "My list (\(captionList.ready.count))")
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 24)
        .background(.black.opacity(0.45), in: .capsule)
        .padding(.bottom, 14)
    }

    private var soundIcon: String {
        switch sound {
        case .keep: "speaker.wave.2.fill"
        case .off: "speaker.slash.fill"
        case .herVoice: "person.wave.2.fill"
        }
    }

    // MARK: Typing on the picture

    private func startEditing() {
        guard progress == nil, frame != nil else { return }
        editing = true
        typing = true
    }

    private var textEntry: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
                .onTapGesture { finishEditing() }
            VStack {
                HStack {
                    Spacer()
                    Button("Done") { finishEditing() }
                        .buttonStyle(StoryBarButton(prominent: true))
                }
                .padding(.horizontal)
                .padding(.top, 8)
                Spacer()
                if split {
                    Text("Split top and bottom: a new line chooses where it splits.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.bottom, 8)
                }
                TextField("", text: $caption, prompt: Text("Type your words").foregroundStyle(.white.opacity(0.5)), axis: .vertical)
                    .font(.system(size: 30, weight: .heavy))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .tint(.white)
                    .lineLimit(1...5)
                    .focused($typing)
                    .padding(.horizontal, 28)
                Spacer()
            }
        }
    }

    private func finishEditing() {
        typing = false
        editing = false
        render()
    }

    // MARK: Saving

    private var savingCover: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView(value: progress ?? 0)
                    .tint(.white)
                    .frame(width: 200)
                Text(status ?? "Saving… \(Int((progress ?? 0) * 100))%")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.white)
                Button("Stop") { job?.cancel() }
                    .buttonStyle(StoryBarButton())
            }
        }
    }

    private func save() {
        let words = words
        guard !words.isEmpty else { return }
        let source = item, kind = item.kind, url = item.url
        let style = style, split = split, blocks = parts.filter { !$0.text.isEmpty }
        let chosen = kind == .video ? sound : .keep
        status = nil
        progress = 0
        job = Task { @MainActor in
            defer { progress = nil; job = nil }
            do {
                let name: String
                if kind == .video {
                    var voiceFile: URL?
                    if chosen == .herVoice {
                        status = "She's reading it…"
                        let file = FoundMediaFetch.tempDirectory.appending(path: "caption-voice-\(UUID().uuidString).caf")
                        guard await VoiceCenter.shared.renderFile(HerVoice.spokenText(words), voice: VoiceCenter.shared.voiceID, to: file) else {
                            throw VideoCaptionBurn.Failure.voiceFailed
                        }
                        try Task.checkCancellation()
                        voiceFile = file
                        status = nil
                    }
                    defer { if let voiceFile { try? FileManager.default.removeItem(at: voiceFile) } }
                    name = try await VideoCaptionBurn.burnVideo(url, parts: blocks, style: style, split: split,
                                                                sound: chosen, voice: voiceFile) { fraction in
                        Task { @MainActor in if progress != nil { progress = fraction } }
                    }
                } else {
                    name = try await VideoCaptionBurn.burnGIF(url, parts: blocks, style: style, split: split)
                }
                // A new row; no link on it, so Remove duplicates never takes it for a copy of the original.
                let copy = FoundItem(kind: kind, fileName: name, sourceURL: nil,
                                     hasAudio: chosen == .keep ? source.hasAudio : chosen == .herVoice)
                // With her voice on it, it plays with sound; otherwise his mute carries over.
                copy.muted = chosen == .keep ? source.muted : false
                copy.hearted = source.hearted
                copy.loops = true
                context.insert(copy)
                try? context.save()
                CaptionListStore.shared.markUsed(words)
                onDone(copy.id)
            } catch is CancellationError {
                status = scenePhase == .background || scenePhase == .inactive
                    ? "It stopped when you left Hope. Tap Save to start again."
                    : "Stopped."
            } catch {
                status = "It didn't save: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
        }
    }
}

/// A round icon with a small label, for the editor's bottom row.
private struct StoryIcon: View {
    let system: String
    let title: String
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: system).font(.title3.weight(.semibold))
            Text(title).font(.caption2.weight(.semibold))
        }
        .foregroundStyle(.white)
        .frame(minWidth: 52, minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Cancel / Save / Done in the editor's top bar.
private struct StoryBarButton: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(prominent ? .black : .white)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.black.opacity(0.5)), in: .capsule)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

/// Draws words onto every frame of a video (re-encoded on the phone with AVFoundation; its own sound
/// kept, taken out, or replaced by her reading of the words) or a GIF. Writes a new file in
/// Application Support/Hope/Images with complete file protection.
enum VideoCaptionBurn {
    enum Failure: LocalizedError {
        case unreadable, exportFailed, voiceFailed
        var errorDescription: String? {
            switch self {
            case .unreadable: "This file can't be read."
            case .exportFailed: "The video couldn't be written."
            case .voiceFailed: "Her voice couldn't read it just now (the phone may be busy with a photo). Try again in a moment."
            }
        }
    }

    enum Sound: String, CaseIterable {
        case keep, off, herVoice
    }

    /// Her reading starts a moment in, so the first word isn't clipped by the player starting.
    static let voiceStart = CMTime(seconds: 0.3, preferredTimescale: 600)

    /// One frame for the editor: a moment in (the very first frame is often black), or a GIF's first frame.
    static func still(of url: URL, video: Bool, maxSide: CGFloat) async -> UIImage? {
        if video {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxSide, height: maxSide)
            let seconds = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            let at = CMTime(seconds: min(1, max(0, seconds * 0.25)), preferredTimescale: 600)
            if let result = try? await generator.image(at: at) { return UIImage(cgImage: result.image) }
            guard let first = try? await generator.image(at: .zero) else { return nil }
            return UIImage(cgImage: first.image)
        }
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url),
                  let first = GIFTools.frames(data, maxSide: Int(maxSide))?.images.first else { return nil }
            return UIImage(cgImage: first)
        }.value
    }

    static func burnGIF(_ url: URL, parts: [CaptionRenderer.FreePart], style: CaptionOverlay.Style, split: Bool) async throws -> String {
        let made = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let data = try? Data(contentsOf: url), var frames = GIFTools.frames(data),
                  let first = frames.images.first else { return nil }
            let size = CGSize(width: first.width, height: first.height)
            let words = CaptionRenderer.free(size: size, parts: parts, style: style, split: split)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            frames.images = frames.images.map { image in
                UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
                    words.draw(in: CGRect(origin: .zero, size: size))
                }.cgImage ?? image
            }
            return GIFTools.encode(frames)
        }.value
        try Task.checkCancellation()
        guard let made else { throw Failure.unreadable }
        let name = "found-\(UUID().uuidString).gif"
        try Storage.writePicture(made, to: Storage.imagesDirectory.appending(path: name))
        return name
    }

    static func burnVideo(_ url: URL, parts: [CaptionRenderer.FreePart], style: CaptionOverlay.Style, split: Bool,
                          sound: Sound = .keep, voice: URL? = nil,
                          progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let source = AVURLAsset(url: url)
        guard let sourceTrack = try await source.loadTracks(withMediaType: .video).first else { throw Failure.unreadable }
        let (natural, transform) = try await sourceTrack.load(.naturalSize, .preferredTransform)
        // Its own sound: export the file as it is. Otherwise a composition with only its picture,
        // plus her reading when she reads it.
        let asset: AVAsset
        if sound == .keep {
            asset = source
        } else {
            let duration = try await source.load(.duration)
            let mix = AVMutableComposition()
            guard let v = mix.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw Failure.exportFailed
            }
            try v.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: sourceTrack, at: .zero)
            v.preferredTransform = transform
            if sound == .herVoice, let voice {
                let reading = AVURLAsset(url: voice)
                guard let speech = try await reading.loadTracks(withMediaType: .audio).first,
                      let a = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw Failure.voiceFailed
                }
                let spoken = try await reading.load(.duration)
                let room = CMTimeSubtract(duration, voiceStart)
                if CMTimeCompare(room, .zero) > 0 {
                    try a.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(spoken, room)), of: speech, at: voiceStart)
                }
            }
            asset = mix
        }
        let turned = CGRect(origin: .zero, size: natural).applying(transform)
        let size = CGSize(width: abs(turned.width).rounded(), height: abs(turned.height).rounded())
        guard size.width > 0, size.height > 0 else { throw Failure.unreadable }

        let overlayImage = CaptionRenderer.free(size: size, parts: parts, style: style, split: split)
        guard let overlayCG = overlayImage.cgImage else { throw Failure.exportFailed }
        let overlay = CIImage(cgImage: overlayCG)
        // H.264 wants even sizes.
        let render = CGSize(width: (size.width / 2).rounded(.up) * 2, height: (size.height / 2).rounded(.up) * 2)
        let lift = render.height - size.height
        let background = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: render))

        let composition = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
            var frame = request.sourceImage
            frame = frame.transformed(by: CGAffineTransform(translationX: -frame.extent.minX, y: lift - frame.extent.minY))
            let words = overlay.transformed(by: CGAffineTransform(translationX: 0, y: lift))
            let out = words.composited(over: frame.composited(over: background))
                .cropped(to: CGRect(origin: .zero, size: render))
            request.finish(with: out, context: nil)
        }
        composition.renderSize = render

        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw Failure.exportFailed
        }
        export.videoComposition = composition
        export.shouldOptimizeForNetworkUse = false
        let temp = FoundMediaFetch.tempDirectory.appending(path: "caption-\(UUID().uuidString).mp4")
        let watcher = Task {
            for await state in export.states(updateInterval: 0.25) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }
        do {
            try await export.export(to: temp, as: .mp4)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
        let name = "found-\(UUID().uuidString).mp4"
        let target = Storage.imagesDirectory.appending(path: name)
        try FileManager.default.moveItem(at: temp, to: target)
        Storage.protect(target)
        return name
    }
}

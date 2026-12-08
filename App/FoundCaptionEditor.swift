import SwiftUI
import SwiftData
import AVFoundation
import CoreImage
import UIKit
import HopeCore

/// Captions on a Found video or GIF (his request), opened from the Found viewer's captions button.
/// The same caption controls as the Studio caption editor (his words or his list, Where, Style, band,
/// drag to place) on one still frame with the words live; Save makes a NEW captioned copy in Found
/// and the original stays as it was. No model is loaded: the words are drawn, never generated, and
/// nothing is screened (his rule for what he brings in). Everything stays inside Hope.
struct FoundCaptionSheet: View {
    let item: FoundItem
    /// Called with the new copy's id after a save, or nil when he closes without saving.
    var onDone: (UUID?) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("captionPlacement") private var lastPlacement = CaptionLayout.Placement.onPhoto.rawValue
    @AppStorage("captionBand") private var lastBand = CaptionLayout.Band.auto.rawValue
    @State private var caption = ""
    @State private var position: CaptionOverlay.Position = .bottom
    @State private var style: CaptionOverlay.Style = .outline
    @State private var placement: CaptionLayout.Placement = .onPhoto
    @State private var band: CaptionLayout.Band = .auto
    @State private var frame: UIImage?
    @State private var loadFailed = false
    @State private var dragSpot: CaptionSpot?
    @State private var captionList = CaptionListStore.shared
    @State private var pickingFromList = false
    /// 0...1 while the captioned copy is being made.
    @State private var progress: Double?
    @State private var status: String?
    @State private var job: Task<Void, Never>?
    /// What the new video sounds like (his request): its own sound, none, or her voice reading the words.
    @AppStorage("foundCaptionSound") private var soundRaw = VideoCaptionBurn.Sound.keep.rawValue
    private var voiceReady: Bool { VoiceModelStore.isInstalled }
    private var sound: VideoCaptionBurn.Sound {
        let picked = VideoCaptionBurn.Sound(rawValue: soundRaw) ?? .keep
        return picked == .herVoice && !voiceReady ? .keep : picked
    }

    private var words: String { CaptionOverlay.verbatim(caption) }

    var body: some View {
        NavigationStack {
            // The picture stays pinned above the options (his request): scrolling the options never
            // touches it, and only a drag on the picture itself moves the words.
            VStack(spacing: 0) {
            VStack(spacing: 6) {
                preview
                    .frame(maxWidth: .infinity, maxHeight: 300)
                    .clipShape(.rect(cornerRadius: 10))
                Text("Drag up or down on the picture to move the words.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            Form {
                Section("Caption") {
                    TextField("Words to put on it", text: $caption, axis: .vertical)
                        .lineLimit(1...3)
                    Button(captionList.ready.isEmpty ? "Pick from my list" : "Pick from my list (\(captionList.ready.count) left)",
                           systemImage: "list.bullet.rectangle") { pickingFromList = true }
                    styleRows
                }
                if item.kind == .video {
                    Section {
                        Picker("Sound", selection: $soundRaw) {
                            ForEach(VideoCaptionBurn.Sound.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                        }
                        .pickerStyle(.segmented)
                    } header: {
                        Text("Sound")
                    } footer: {
                        if (VideoCaptionBurn.Sound(rawValue: soundRaw) ?? .keep) == .herVoice && !voiceReady {
                            Text("Download her voice first (her Info page > Her voice). Until then the video keeps its own sound.")
                        } else {
                            switch sound {
                            case .keep: Text(item.hasAudio ? "The video keeps its own sound." : "This video has no sound of its own.")
                            case .off: Text("The new video is silent.")
                            case .herVoice: Text("The video's own sound is taken out and she reads the words once, from the start, in her voice. Anything past the end of the video is cut.")
                            }
                        }
                    }
                }
                Section {
                    if let progress {
                        HStack(spacing: 10) {
                            ProgressView(value: progress)
                            Text("\(Int(progress * 100))%").font(.footnote.monospacedDigit())
                            Button("Stop") { job?.cancel() }.font(.footnote)
                        }
                    } else {
                        Button("Save captioned copy", systemImage: "square.and.arrow.down") { save() }
                            .disabled(words.isEmpty || frame == nil)
                    }
                    if let status {
                        Text(status).font(.footnote).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(item.kind == .video
                         ? "Makes a new video in Found with the words on every frame; the original stays. Keep Hope open until it's done (a minute or so for a long clip)."
                         : "Makes a new GIF in Found with the words on every frame; the original stays.")
                }
            }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(item.kind == .video ? "Caption video" : "Caption GIF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        job?.cancel()
                        onDone(nil)
                    }
                }
            }
            .sheet(isPresented: $pickingFromList) {
                NavigationStack {
                    CaptionListPicker { picked in caption = picked }
                }
            }
            // Close button only: a downward drag on the picture moves the words, never closes the sheet.
            .interactiveDismissDisabled(true)
            .onChange(of: placement) { lastPlacement = placement.rawValue }
            .onChange(of: band) { lastBand = band.rawValue }
            .onChange(of: scenePhase) {
                // The video encoder needs the GPU, which iOS doesn't give apps in the background.
                if scenePhase == .background, item.kind == .video { job?.cancel() }
            }
            .task {
                captionList.loadIfNeeded()
                placement = CaptionLayout.Placement(rawValue: lastPlacement) ?? .onPhoto
                band = CaptionLayout.Band(rawValue: lastBand) ?? .auto
                frame = await VideoCaptionBurn.still(of: item.url, video: item.kind == .video, maxSide: 1024)
                loadFailed = frame == nil
            }
        }
    }

    /// Same rows as the Studio caption editor.
    @ViewBuilder private var styleRows: some View {
        Picker("Where", selection: Binding(
            get: { CaptionSpot(placement: placement, position: position) },
            set: { spot in
                placement = spot.placement
                if let at = spot.position { position = at }
            })) {
            ForEach(CaptionSpot.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        if placement.isOffPhoto {
            Picker("Band color", selection: $band) {
                ForEach(CaptionLayout.Band.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Text("The words sit in a band \(placement == .above ? "above" : "below") the video, so none of it is covered.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Picker("Style", selection: $style) {
                ForEach(CaptionOverlay.Style.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var baked: UIImage? {
        guard let frame else { return nil }
        guard !words.isEmpty else { return frame }
        return CaptionRenderer.bake(frame, text: words, position: position, style: style, placement: placement, band: band)
    }

    @ViewBuilder private var preview: some View {
        let image = baked
        ZStack {
            Color(white: 0.1)
            if let image {
                GeometryReader { geo in
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .highPriorityGesture(DragGesture(minimumDistance: 10)
                            .onChanged { value in
                                guard progress == nil else { return }
                                dragSpot = CaptionSpot.forDrag(fraction: value.location.y / max(1, geo.size.height))
                            }
                            .onEnded { _ in
                                guard let spot = dragSpot else { return }
                                dragSpot = nil
                                placement = spot.placement
                                if let at = spot.position { position = at }
                            })
                        .overlay(alignment: .top) {
                            if let dragSpot {
                                Text(dragSpot.label)
                                    .font(.footnote.bold())
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(.black.opacity(0.7), in: .capsule)
                                    .foregroundStyle(.white)
                                    .offset(y: dragSpot.guideFraction * geo.size.height - 14)
                                    .allowsHitTesting(false)
                            }
                        }
                }
            } else if loadFailed {
                Text("This file can't be read.").font(.footnote).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .aspectRatio(aspect(image), contentMode: .fit)
    }

    private func aspect(_ image: UIImage?) -> CGFloat {
        guard let image, image.size.height > 0 else { return 1 }
        return min(max(image.size.width / image.size.height, 0.5), 2)
    }

    private func save() {
        let words = words
        guard !words.isEmpty else { return }
        let source = item, kind = item.kind, url = item.url
        let position = position, style = style, placement = placement, band = band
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
                    name = try await VideoCaptionBurn.burnVideo(url, text: words, position: position, style: style,
                                                                placement: placement, band: band,
                                                                sound: chosen, voice: voiceFile) { fraction in
                        Task { @MainActor in if progress != nil { progress = fraction } }
                    }
                } else {
                    name = try await VideoCaptionBurn.burnGIF(url, text: words, position: position, style: style,
                                                              placement: placement, band: band)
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

/// Draws words onto every frame of a video (re-encoded on the phone with AVFoundation; its own sound
/// kept, taken out, or replaced by her reading of the words) or a GIF. Writes a new file in Application Support/Hope/Images with complete file protection.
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
        var label: String {
            switch self {
            case .keep: "Its own"
            case .off: "None"
            case .herVoice: "Her voice"
            }
        }
    }

    /// Her reading starts a moment in, so the first word isn't clipped by the player starting.
    static let voiceStart = CMTime(seconds: 0.3, preferredTimescale: 600)

    /// One frame for the preview: a moment in (the very first frame is often black), or a GIF's first frame.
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

    static func burnGIF(_ url: URL, text: String, position: CaptionOverlay.Position, style: CaptionOverlay.Style,
                        placement: CaptionLayout.Placement, band: CaptionLayout.Band) async throws -> String {
        let made = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return GIFTools.captioned(data, text: text, position: position, style: style, placement: placement, band: band)
        }.value
        try Task.checkCancellation()
        guard let made else { throw Failure.unreadable }
        let name = "found-\(UUID().uuidString).gif"
        try Storage.writePicture(made, to: Storage.imagesDirectory.appending(path: name))
        return name
    }

    static func burnVideo(_ url: URL, text: String, position: CaptionOverlay.Position, style: CaptionOverlay.Style,
                          placement: CaptionLayout.Placement, band: CaptionLayout.Band,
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

        // Band color from one frame, so it never flickers.
        var color: UIColor?
        if placement.isOffPhoto {
            let frame = await still(of: url, video: true, maxSide: 256)
            color = frame.map { CaptionRenderer.bandColor(band, image: $0) } ?? .black
        }
        let overlayImage = CaptionRenderer.overlay(size: size, text: text, position: position, style: style,
                                                   placement: placement, band: band, bandColor: color)
        guard let overlayCG = overlayImage.cgImage else { throw Failure.exportFailed }
        let overlay = CIImage(cgImage: overlayCG)
        let canvas = overlay.extent.size
        // H.264 wants even sizes.
        let render = CGSize(width: (canvas.width / 2).rounded(.up) * 2, height: (canvas.height / 2).rounded(.up) * 2)
        // Where the frame sits, in Core Image's bottom-left coordinates: at the top of the canvas when
        // the band is below, at the bottom when the band is above, or the whole canvas on the frame.
        let frameY: CGFloat = placement == .below ? render.height - size.height : 0
        let overlayY: CGFloat = render.height - canvas.height
        let background = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: render))

        let composition = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
            var frame = request.sourceImage
            frame = frame.transformed(by: CGAffineTransform(translationX: -frame.extent.minX, y: frameY - frame.extent.minY))
            let words = overlay.transformed(by: CGAffineTransform(translationX: 0, y: overlayY))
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

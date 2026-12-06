import SwiftUI
import SwiftData
import UIKit
import UniformTypeIdentifiers
import HopeCore

/// Studio > Captioned photos > Make a GIF: 2 to 20 pictures from the library, or a sequence of
/// variations of one of her photos (same seed, one small change per frame). Frame timing, looping
/// and a caption on every frame. The GIF is written into Hope's protected library only.
///
/// Motion (build 19, his request): Current (the frames swap), Warp (one picture moved smoothly),
/// In-between (frames filled in along the motion) or AI video (an optional video model). Compare
/// makes the same source with each so he can see them side by side.
struct GIFMakerView: View {
    /// "Make it move" on one of her photos: that photo starts picked (warp and AI video use it alone).
    var startWith: UUID? = nil
    var onMade: (CaptionedPhoto) -> Void

    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @State private var photos: [CaptionedPhoto] = []

    enum Mode: String, CaseIterable { case library = "From the library", variations = "Variations" }
    @State private var mode: Mode = .library
    @State private var selected: [UUID] = []
    @State private var base: UUID?
    @AppStorage("gifVariationLines") private var variationLines = ""
    @AppStorage(GIFMotion.defaultsKey) private var motionRaw = GIFMotion.current.rawValue
    @AppStorage(GIFMotion.warpPresetKey) private var presetRaw = MotionWarp.Preset.drip.rawValue
    @State private var warpStrength = 0.6
    @State private var mask = MotionMask()
    @State private var painting = false
    @State private var frameCount = 4
    @State private var delay = 0.4
    @State private var loops = 0
    @State private var caption = ""
    @State private var position: CaptionOverlay.Position = .bottom
    @State private var style: CaptionOverlay.Style = .outline
    @AppStorage("captionPlacement") private var placementRaw = CaptionLayout.Placement.onPhoto.rawValue
    @AppStorage("captionBand") private var bandRaw = CaptionLayout.Band.auto.rawValue
    private var placement: CaptionLayout.Placement { CaptionLayout.Placement(rawValue: placementRaw) ?? .onPhoto }
    private var band: CaptionLayout.Band { CaptionLayout.Band(rawValue: bandRaw) ?? .auto }
    @State private var working: String?
    @State private var progress: Double?
    @State private var status: String?
    @State private var task: Task<Void, Never>?
    @State private var compared: [ComparedGIF] = []
    @State private var showCompare = false
    private var video: VideoMotionModel { VideoMotionModel.shared }
    /// Whether he's still on this screen; a run he left keeps going on the Jobs screen and its GIFs go
    /// to the library without pulling him back here.
    final class Presence { var visible = true }
    @State private var presence = Presence()

    private let columns = [GridItem(.adaptive(minimum: 80), spacing: 4)]
    private var madeHere: [CaptionedPhoto] { photos.filter { !$0.imported && $0.seed != nil && !$0.request.isEmpty } }
    private var changes: [String] {
        variationLines.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private var motion: GIFMotion { GIFMotion(rawValue: motionRaw) ?? .current }
    private var preset: MotionWarp.Preset { MotionWarp.Preset(rawValue: presetRaw) ?? .drip }
    /// The one picture Warp and AI video start from: the first one picked, or her photo.
    private var sourcePhoto: CaptionedPhoto? {
        switch mode {
        case .library: selected.first.flatMap { id in photos.first { $0.id == id } }
        case .variations: photos.first { $0.id == base }
        }
    }
    private var keyframesReady: Bool {
        switch mode {
        case .library: (2...20).contains(selected.count)
        case .variations: base != nil && modelStore.imageState == .ready && !chat.isBusy
        }
    }
    private func ready(_ m: GIFMotion) -> Bool {
        switch m {
        case .current, .inBetween: keyframesReady
        case .warp: sourcePhoto != nil
        case .aiVideo: sourcePhoto != nil && video.isReady
        }
    }
    private var canMake: Bool { working == nil && ready(motion) }
    private var canCompare: Bool { working == nil && keyframesReady && sourcePhoto != nil }

    var body: some View {
        // Pushed from Captioned photos (+ > Make a GIF), the old Form with a LazyVGrid in a row and
        // an @Query got the main thread stuck in an endless update loop (CI sample: layoutSubviews
        // re-running GIFMakerView.body and its query fetch, over and over), so iOS killed the app.
        // Now a plain ScrollView, and the photos are read once.
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                NavigationLink {
                    GIFFromLinkView { _ in }
                } label: {
                    Label("GIF from a Reddit post or link", systemImage: "link")
                }
                Picker("Frames", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                if mode == .library {
                    GIFBlock(title: "Pick 2 to 20, in order (\(selected.count) picked)",
                             footer: motion == .warp || motion == .aiVideo ? "\(motion.label) uses only the first one picked." : nil) {
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(photos) { photo in
                                Button { toggle(photo.id) } label: {
                                    StudioThumb(fileName: photo.plainFileName ?? photo.fileName)
                                        .overlay(alignment: .topTrailing) {
                                            if let index = selected.firstIndex(of: photo.id) {
                                                Text("\(index + 1)").font(.caption.bold()).foregroundStyle(.white)
                                                    .frame(width: 22, height: 22).background(.tint, in: .circle).padding(4)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(selected.contains(photo.id) ? "Frame \((selected.firstIndex(of: photo.id) ?? 0) + 1)" : "Add as a frame")
                            }
                        }
                    }
                } else {
                    GIFBlock(title: "Same seed, a small change per frame",
                             footer: "Each frame keeps her seed and the photo's description; the lines you write here (kept on this phone only) are used in turn. Rendering takes a while per frame.") {
                        if madeHere.isEmpty {
                            Text("Make a photo of her here first; its seed keeps every frame alike.").foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(madeHere) { photo in
                                Button { base = photo.id; mask = MotionMask() } label: {
                                    StudioThumb(fileName: photo.plainFileName ?? photo.fileName)
                                        .overlay {
                                            if base == photo.id { RoundedRectangle(cornerRadius: 8).stroke(.tint, lineWidth: 3) }
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Stepper("Frames: \(frameCount)", value: $frameCount, in: 2...12)
                        TextField("One small change per frame (optional)", text: $variationLines, axis: .vertical)
                            .lineLimit(2...8)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                motionBlock

                if motion == .current || motion == .inBetween {
                    GIFBlock(title: "Timing") {
                        Text("Each frame: \(delay.formatted(.number.precision(.fractionLength(2)))) s"
                             + (motion == .inBetween ? " (with \(FrameInterpolation.defaultInBetweens) in-betweens)" : ""))
                        Slider(value: $delay, in: 0.05...2, step: 0.05)
                        Stepper(loops == 0 ? "Loops forever" : "Plays \(loops) time\(loops == 1 ? "" : "s")", value: $loops, in: 0...10)
                    }
                }
                GIFBlock(title: "Caption (on every frame)") {
                    TextField("Words to put on it", text: $caption, axis: .vertical).lineLimit(1...3)
                        .textFieldStyle(.roundedBorder)
                    Picker("Caption", selection: $placementRaw) {
                        ForEach(CaptionLayout.Placement.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    if placement.isOffPhoto {
                        Picker("Band color", selection: $bandRaw) {
                            ForEach(CaptionLayout.Band.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                        }
                        .pickerStyle(.segmented)
                    } else {
                        Picker("Position", selection: $position) {
                            ForEach(CaptionOverlay.Position.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Picker("Style", selection: $style) {
                            ForEach(CaptionOverlay.Style.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                GIFBlock(footer: "Kept inside Hope only, never saved to Photos or shared.") {
                    if let working {
                        HStack {
                            if let progress { ProgressView(value: progress).frame(width: 60) } else { ProgressView() }
                            Text(working).font(.callout)
                            Spacer()
                            Button("Stop") { stopNow() }
                        }
                        if let phase = chat.pictureStatus { Text(phase).font(.footnote).foregroundStyle(.secondary) }
                    } else {
                        Button("Make GIF (\(motion.label))") { run([motion]) }
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
                            .disabled(!canMake)
                        Button("Compare all motions") { run(compareList) }
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                            .disabled(!canCompare)
                        Text(compareNote).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Make a GIF")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Read once, not through @Query: nothing here changes the library while it's open.
            let descriptor = FetchDescriptor<CaptionedPhoto>(predicate: #Predicate { $0.isAnimated == false },
                                                             sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
            photos = (try? context.fetch(descriptor)) ?? []
            if let startWith, selected.isEmpty, photos.contains(where: { $0.id == startWith }) {
                selected = [startWith]
                base = startWith
            }
            video.refresh()
            #if DEBUG
            if UITestHarness.screen != nil { UITestHarness.note("GIF maker on screen (\(photos.count) pictures to pick from)") }
            #endif
        }
        .sheet(isPresented: $painting) {
            if let photo = sourcePhoto, let name = photo.plainFileName ?? photo.fileName {
                MotionMaskPainter(fileName: name, mask: $mask)
            }
        }
        .sheet(isPresented: $showCompare) {
            MotionCompareView(items: compared)
        }
        .onAppear { presence.visible = true }
        // Leaving doesn't stop it: it goes on as a job (Jobs screen: progress, Stop) and lands in the library.
        .onDisappear { presence.visible = false }
    }

    /// The Motion picker and its settings.
    @ViewBuilder private var motionBlock: some View {
        GIFBlock(title: "Motion", footer: motion.explanation) {
            Picker("Motion", selection: $motionRaw) {
                ForEach(GIFMotion.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            switch motion {
            case .warp:
                Picker("Movement", selection: $presetRaw) {
                    ForEach(MotionWarp.Preset.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                Text("How much: \(Int(warpStrength * 100))%")
                Slider(value: $warpStrength, in: 0.1...1)
                HStack {
                    Button(mask.isEmpty ? "Paint where it moves" : "Change where it moves") { painting = true }
                        .disabled(sourcePhoto == nil)
                    Spacer()
                    if !mask.isEmpty { Button("Clear", role: .destructive) { mask = MotionMask() } }
                }
                Text(mask.isEmpty ? "Not painted: \(preset.defaultArea) move." : "Only the painted area moves.")
                    .font(.footnote).foregroundStyle(.secondary)
            case .aiVideo:
                Text(video.statusText).font(.footnote).foregroundStyle(.secondary)
                if case .working(_, let fraction) = video.state { ProgressView(value: fraction) }
                switch video.state {
                case .missing, .failed:
                    Button("Download the AI video model (about 1.6 GB)") { video.download() }
                case .working:
                    Button("Stop the download", role: .destructive) { video.cancel() }
                case .ready:
                    Text("Takes a few minutes. You can leave this screen: it keeps going on the Jobs screen (progress and Stop there too), steps aside while she answers you, and waits while Hope is in the background.")
                        .font(.footnote).foregroundStyle(.secondary)
                default:
                    EmptyView()
                }
            default:
                EmptyView()
            }
        }
    }

    /// Compare: every motion that can run, from the same source.
    private var compareList: [GIFMotion] {
        GIFMotion.allCases.filter { $0 != .aiVideo || video.isReady }
    }
    private var compareNote: String {
        let names = compareList.map(\.label).joined(separator: ", ")
        let needs = mode == .library ? "pick 2 or more (the first is used for Warp\(video.isReady ? " and AI video" : ""))" : "pick one of her photos"
        return "Compare makes \(names) from the same source; \(needs)." + (video.isReady ? "" : " AI video: \(video.shortStatus).")
    }

    private func toggle(_ id: UUID) {
        if let index = selected.firstIndex(of: id) {
            selected.remove(at: index)
            if index == 0 { mask = MotionMask() }
        } else if selected.count < 20 {
            selected.append(id)
        }
    }

    private func url(_ name: String) -> URL { Storage.imagesDirectory.appending(path: name) }

    /// Stops only this GIF (her chat keeps going). A drawn frame stops at once, even mid model load
    /// (studioPicture lets go); the video model stops after the model call it's in (at most one
    /// step), so two big models are never in memory together.
    private func stopNow() {
        task?.cancel()
        if working != nil { working = "Stopping…" }
    }

    /// Makes one GIF per motion in `motions` (one for Make, all for Compare). Keyframes are drawn
    /// once and shared by Current and In-between. Runs on in the background like other renders,
    /// shows progress, stops on Stop, and lets go of the picture model when it ends either way.
    private func run(_ motions: [GIFMotion]) {
        status = nil
        let words = CaptionOverlay.verbatim(caption)
        if ImagePrompt.mentionsMinor(words) {
            status = "She can't make that. Everyone has to be an adult."
            return
        }
        let jobID = UUID()
        let cancelled = StopFlag()
        let finished = StopFlag()
        let title = motions.count > 1 ? "GIF motion comparison" : "GIF (\(motions.first?.label ?? "Current"))"
        JobCenter.shared.track(jobID, kind: .gif, title: title, cancel: { cancelled.value = true; task?.cancel() })
        BackgroundRender.shared.begin(job: jobID, work: .gif, seed: nil) { task?.cancel() }
        let total = Double(motions.count)
        let presence = self.presence
        task = Task { await JobCenter.$current.withValue(jobID) {
            var produced = false
            var made: [ComparedGIF] = []
            defer {
                working = nil
                progress = nil
                BackgroundRender.shared.end(job: jobID, produced: produced, keepQueued: false)
                if !cancelled.value {
                    JobCenter.shared.finish(jobID, finished.value ? .done : (Task.isCancelled ? .cancelled : .failed),
                                            reason: finished.value ? nil : (status ?? "Stopped."))
                }
                chat.releasePictureModel()
            }
            var keys: [CGImage]?
            var request = ""
            for (index, current) in motions.enumerated() {
                if Task.isCancelled { break }
                let label = motions.count > 1 ? "\(current.label) (\(index + 1) of \(motions.count))" : current.label
                let report: @Sendable (Double) -> Void = { fraction in
                    Task { @MainActor in
                        let overall = (Double(index) + min(max(fraction, 0), 1)) / total
                        progress = overall
                        BackgroundRender.shared.progress(job: jobID, fraction: overall)
                        let detail = current == .aiVideo ? "\(label): \(VideoMotion.stageText(fraction))" : label
                        if current == .aiVideo { working = detail }
                        JobCenter.shared.progress(jobID, overall, detail: detail)
                    }
                }
                do {
                    var frames: [CGImage]
                    var frameDelay = delay
                    var note: String?
                    switch current {
                    case .current, .inBetween:
                        if keys == nil {
                            working = "\(label): drawing the frames…"
                            let drawn = try await keyframes(report: report)
                            keys = drawn.frames
                            request = drawn.request
                        }
                        guard let keys, keys.count >= 2 else { throw MotionProblem("At least two frames are needed.") }
                        if current == .current {
                            frames = keys
                        } else {
                            working = "\(label): filling in between…"
                            let filled = try await GIFMotionRender.inBetween(GIFTools.fitted(keys), loop: loops == 0, progress: report)
                            frames = filled.frames
                            frameDelay = FrameInterpolation.delay(keyDelay: delay, inBetweens: FrameInterpolation.defaultInBetweens)
                            if filled.flowPairs == 0 { note = "Motion couldn't be measured on this phone, so the frames blend instead." }
                        }
                    case .warp:
                        working = "\(label): moving the picture…"
                        guard let source = sourceImage() else { throw MotionProblem("Pick a picture first.") }
                        frames = try await GIFMotionRender.warp(source, preset: preset, strength: Float(warpStrength),
                                                                mask: mask.isEmpty ? nil : mask, progress: report)
                        frameDelay = MotionWarp.frameDelay
                    case .aiVideo:
                        working = "\(label): the video model is drawing…"
                        guard let photo = sourcePhoto, let source = sourceImage() else { throw MotionProblem("Pick a picture first.") }
                        let prompt = photo.request
                        frames = try await chat.exclusiveVideoWork {
                            try await VideoMotionModel.shared.render(source: source, description: prompt,
                                                                     gate: chat.videoGate(job: jobID), progress: report)
                        }
                        frameDelay = VideoMotionModel.frameDelay
                    }
                    try Task.checkCancellation()
                    working = "\(label): writing the GIF…"
                    let photo = try await save(frames, delay: frameDelay, request: request.isEmpty ? (sourcePhoto?.request ?? "") : request, words: words)
                    made.append(ComparedGIF(motion: current, photo: photo, note: note))
                    produced = true
                } catch is CancellationError {
                    break
                } catch {
                    if Task.isCancelled { break }
                    let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    if motions.count == 1 {
                        status = "The GIF didn't come out: \(reason)"
                        return
                    }
                    made.append(ComparedGIF(motion: current, photo: nil, note: reason))
                }
            }
            if Task.isCancelled {
                status = made.isEmpty ? "Stopped." : "Stopped. \(made.filter { $0.photo != nil }.count) made before that are in your GIF library."
                if made.count > 1, presence.visible { compared = made; showCompare = true }
                return
            }
            finished.value = produced
            guard presence.visible else { return }
            if motions.count == 1, let only = made.first?.photo {
                onMade(only)
            } else if !made.isEmpty {
                compared = made
                showCompare = true
            }
        } }
    }

    struct MotionProblem: LocalizedError {
        var text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    /// The first picked picture, or her photo, at motion size.
    private func sourceImage() -> CGImage? {
        guard let photo = sourcePhoto, let name = photo.plainFileName ?? photo.fileName,
              let data = try? Data(contentsOf: url(name)) else { return nil }
        return GIFTools.frames(data, maxSide: 1024)?.images.first
    }

    /// The keyframes: the picked pictures, or her photo redrawn once per change.
    private func keyframes(report: @escaping @Sendable (Double) -> Void) async throws -> (frames: [CGImage], request: String) {
        var frames: [CGImage] = []
        switch mode {
        case .library:
            for id in selected {
                guard let photo = photos.first(where: { $0.id == id }),
                      let name = photo.plainFileName ?? photo.fileName,
                      let data = try? Data(contentsOf: url(name)),
                      let image = GIFTools.frames(data, maxSide: 1024)?.images.first else { continue }
                frames.append(image)
            }
            return (frames, "")
        case .variations:
            guard let photo = photos.first(where: { $0.id == base }), let seed = photo.seed else { throw MotionProblem("Pick one of her photos.") }
            let lines = changes
            for index in 0..<frameCount {
                try Task.checkCancellation()
                report(Double(index) / Double(frameCount))
                let change = lines.isEmpty ? "" : lines[index % lines.count]
                let description = change.isEmpty ? photo.request : photo.request + ", " + change
                do {
                    let (image, _) = try await chat.studioPicture(scene: description, request: description,
                                                                  seed: UInt32(truncatingIfNeeded: seed),
                                                                  fixedChatPhoto: FeatureFlags.chatPhotoFixOn,
                                                                  context: context, modelStore: modelStore)
                    frames.append(image)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw MotionProblem("Frame \(index + 1) didn't come out: \(error.localizedDescription)")
                }
            }
            return (frames, photo.request)
        }
    }

    /// Writes one GIF (and its captioned copy) into the library.
    private func save(_ frames: [CGImage], delay frameDelay: Double, request: String, words: String) async throws -> CaptionedPhoto {
        guard frames.count >= 2 else { throw MotionProblem("At least two frames are needed.") }
        let gifFrames = GIFTools.Frames(images: GIFTools.fitted(frames), delays: Array(repeating: frameDelay, count: frames.count), loops: loops)
        let position = position, style = style, placement = placement, band = band
        let result: (plain: Data, captioned: Data?)? = await Task.detached(priority: .userInitiated) {
            guard let plain = GIFTools.encode(gifFrames) else { return nil }
            let captioned = words.isEmpty ? nil : GIFTools.captioned(plain, text: words, position: position, style: style,
                                                                      placement: placement, band: band)
            return (plain, captioned)
        }.value
        guard let result, let plainName = try? GIFTools.write(result.plain) else { throw MotionProblem("The GIF couldn't be written.") }
        let made = CaptionedPhoto(request: request, caption: words, position: position)
        made.style = style
        made.placement = placement
        made.band = band
        made.imported = true
        made.isAnimated = true
        made.frameDelay = frameDelay
        made.loops = loops
        made.plainFileName = plainName
        made.fileName = result.captioned.flatMap { try? GIFTools.write($0) }
        context.insert(made)
        try? context.save()
        return made
    }
}

/// One result of Compare.
struct ComparedGIF: Identifiable {
    let id = UUID()
    let motion: GIFMotion
    let photo: CaptionedPhoto?
    let note: String?
}

/// The same source made with each motion (each is also in the GIF library). The grid shows each
/// GIF's first frame; it plays when opened full screen.
struct MotionCompareView: View {
    let items: [ComparedGIF]
    @Environment(\.dismiss) private var dismiss
    @State private var focused: ComparedGIF.ID?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 12) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.motion.label).font(.headline)
                            if let photo = item.photo, let name = photo.plainFileName {
                                CompareGridStill(fileName: name) { focused = item.id }
                            } else {
                                RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.15)).aspectRatio(0.75, contentMode: .fit)
                                    .overlay { Text("Not made").foregroundStyle(.secondary) }
                            }
                            if let note = item.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                .padding()
                Text("All of these are in your GIF library. Tap one to see it larger.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            }
            .navigationTitle("Compare motion")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fullScreenCover(item: Binding(get: { items.first { $0.id == focused } }, set: { focused = $0?.id })) { item in
                CompareStrip(items: items, startID: item.id) { focused = nil }
            }
        }
    }
}

/// A GIF's first frame at thumbnail size. It plays in the full-screen strip, not in the compare grid.
private struct CompareGridStill: View {
    let fileName: String
    let onTap: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(image.size.width / max(1, image.size.height), contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.15)).aspectRatio(0.75, contentMode: .fit)
            }
        }
        .clipShape(.rect(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .task(id: fileName) { image = await StudioThumbCache.thumbnail(fileName) }
    }
}

/// The compared GIFs, full screen, in the same order as the grid. Swipe sideways at 1x for the next one.
private struct CompareStrip: View {
    let items: [ComparedGIF]
    let startID: ComparedGIF.ID
    let onClose: () -> Void
    @State private var index = 0
    @State private var zoomed = false

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                ZStack {
                    Color.black
                    if MediaStrip.resident(index, count: items.count).contains(offset),
                       let name = item.photo?.plainFileName,
                       let data = try? Data(contentsOf: Storage.imagesDirectory.appending(path: name)),
                       let image = GIFTools.animatedImage(data) {
                        ZoomableImage(image: image, onZoomed: { if offset == index { zoomed = $0 } },
                                      onDismissEnded: { drag, predicted in
                                          if drag > 120 || predicted > 300 { onClose() }
                                      },
                                      resetZoom: offset != index)
                    }
                }
                .tag(offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .scrollDisabled(zoomed)
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            HStack {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(.white)
                        .padding(12).background(.white.opacity(0.15), in: .circle)
                }
                .accessibilityLabel("Close")
                Spacer()
                Text(MediaStrip.label(index: index, count: items.count))
                    .font(.footnote.monospacedDigit()).foregroundStyle(.white)
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .padding()
        }
        .onAppear { if let found = items.firstIndex(where: { $0.id == startID }) { index = found } }
        .onChange(of: index) { _, _ in zoomed = false }
        .statusBarHidden()
    }
}

/// He paints where the picture should move (Warp). Strokes are kept only while the GIF maker is open.
struct MotionMaskPainter: View {
    let fileName: String
    @Binding var mask: MotionMask
    @Environment(\.dismiss) private var dismiss
    @State private var brush = 0.06
    @State private var image: UIImage?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                GeometryReader { geo in
                    if let image {
                        let fit = fitted(image.size, in: geo.size)
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: image).resizable().frame(width: fit.width, height: fit.height)
                            Canvas { ctx, size in
                                for dab in mask.dabs {
                                    let r = dab.radius * min(size.width, size.height)
                                    ctx.fill(Path(ellipseIn: CGRect(x: dab.x * size.width - r, y: dab.y * size.height - r, width: 2 * r, height: 2 * r)),
                                             with: .color(.cyan.opacity(0.45)))
                                }
                            }
                            .frame(width: fit.width, height: fit.height)
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                                let x = value.location.x / fit.width, y = value.location.y / fit.height
                                guard (0...1).contains(x), (0...1).contains(y) else { return }
                                mask.dabs.append(.init(x: x, y: y, radius: brush))
                            })
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                HStack {
                    Text("Brush")
                    Slider(value: $brush, in: 0.02...0.15)
                }
                .padding(.horizontal)
                Text("Paint over what should move, like the liquid that should drip or the hair that should sway.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            }
            .navigationTitle("Where it moves")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Clear") { mask = MotionMask() } }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task {
                if let data = try? Data(contentsOf: Storage.imagesDirectory.appending(path: fileName)),
                   let first = GIFTools.frames(data, maxSide: 1024)?.images.first {
                    image = UIImage(cgImage: first)
                }
            }
        }
    }

    private func fitted(_ size: CGSize, in box: CGSize) -> CGSize {
        let scale = min(box.width / max(1, size.width), box.height / max(1, size.height))
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}

/// Studio > Captioned photos > GIF from a link: he pastes or types a link (or pastes a GIF itself),
/// and it's downloaded only when he taps Download. It must really be an image; it's kept in Hope's
/// protected library with the link as a note, plays animated, and can be captioned.
struct GIFFromLinkView: View {
    var onSaved: (CaptionedPhoto) -> Void

    @Environment(\.modelContext) private var context
    @State private var link = ""
    @State private var downloading = false
    @State private var status: String?
    @State private var pending: (data: Data, kind: ImageImport.Kind, source: String?)?
    @State private var confirmAdult = false
    /// A Reddit gallery: he picks which item.
    @State private var choices: [RedditLink.Media] = []
    @State private var choosing = false

    var body: some View {
        Form {
            Section {
                TextField("https://…", text: $link, axis: .vertical)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack(spacing: 16) {
                    Button("Paste", systemImage: "doc.on.clipboard") { paste() }
                    Spacer()
                    Button(downloading ? "Downloading…" : "Download") { download() }
                        .disabled(downloading || ImageImport.link(link) == nil)
                }
                .buttonStyle(.borderless)
                if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text("Nothing is fetched until you tap Download, and only from this link. Use the direct link to a GIF or image file, or a Reddit post (its GIF or video becomes a GIF, up to \(Int(VideoGIFLimits.maxSeconds)) seconds). It's kept inside Hope only, never saved to Photos or shared.")
            }
        }
        .navigationTitle("GIF from a link")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $choosing) {
            NavigationStack {
                List(choices) { item in
                    Button {
                        choosing = false
                        fetch(item)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(item.label)
                            Text([item.kind.rawValue.uppercased(), item.width > 0 ? "\(item.width) x \(item.height)" : nil].compactMap { $0 }.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle("Which one?")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Add this to your library?", isPresented: $confirmAdult, titleVisibility: .visible) {
            Button("Yes, anyone in it is an adult (18+)") { save() }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text("Only images where everyone is an adult.")
        }
    }

    private func paste() {
        let board = UIPasteboard.general
        if let gif = board.data(forPasteboardType: UTType.gif.identifier), ImageImport.kind(gif) == .gif {
            pending = (gif, .gif, nil)
            confirmAdult = true
        } else if let url = board.url {
            link = url.absoluteString
        } else if let text = board.string {
            link = text
        } else if let image = board.image, let png = image.pngData() {
            pending = (png, .png, nil)
            confirmAdult = true
        } else {
            status = "There's no link or GIF on the clipboard."
        }
    }

    private func download() {
        downloading = true
        status = nil
        let text = link
        if let url = ImageImport.link(text), RedditLink.target(url) != nil {
            // A Reddit post: read its public JSON on the phone, find the GIF or video in it.
            status = "Reading the post…"
            Task {
                do {
                    let found = try await LinkImageDownload.redditMedia(url)
                    if found.count > 1, found.contains(where: { $0.label.hasPrefix("Item") }) {
                        downloading = false
                        status = nil
                        choices = found
                        choosing = true
                    } else if let first = found.first {
                        fetch(first)
                    }
                } catch {
                    downloading = false
                    status = error.localizedDescription
                }
            }
            return
        }
        Task {
            defer { downloading = false }
            do {
                let result = try await LinkImageDownload.fetch(text)
                pending = (result.data, result.kind, result.url.absoluteString)
                confirmAdult = true
            } catch {
                status = error.localizedDescription
            }
        }
    }

    /// One Reddit item: a GIF or image as it is, a video made into a GIF on the phone.
    private func fetch(_ item: RedditLink.Media) {
        downloading = true
        status = item.kind == .video ? "Downloading the video…" : "Downloading…"
        Task {
            defer { downloading = false }
            do {
                let got = try await LinkImageDownload.download(item)
                if let file = got.videoFile {
                    defer { try? FileManager.default.removeItem(at: file) }
                    status = "Making the GIF…"
                    let gif = try await Task.detached(priority: .userInitiated) { try await VideoGIF.make(from: file) }.value
                    pending = (gif, .gif, link)
                } else if let data = got.data, let kind = ImageImport.kind(data) {
                    pending = (data, kind, link)
                } else {
                    throw LinkImageDownload.Failure.notImage
                }
                status = nil
                confirmAdult = true
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func save() {
        guard let pending else { return }
        self.pending = nil
        let photo = CaptionedPhoto(request: "", caption: "", position: .bottom)
        photo.imported = true
        photo.sourceURL = pending.source
        do {
            if pending.kind == .gif, GIFTools.frameCount(pending.data) > 1 {
                photo.isAnimated = true
                photo.plainFileName = try GIFTools.write(pending.data)
            } else {
                photo.plainFileName = try ChatController.importStudioPhoto(pending.data)
            }
        } catch {
            status = "That image couldn't be read."
            return
        }
        context.insert(photo)
        try? context.save()
        status = "Saved to your GIF library."
        onSaved(photo)
    }
}

/// One group of the GIF maker's settings: a small header, the controls on a card, a footnote.
private struct GIFBlock<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.footnote).foregroundStyle(.secondary).textCase(.uppercase)
            }
            VStack(alignment: .leading, spacing: 12) { content }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.11), in: .rect(cornerRadius: 12))
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

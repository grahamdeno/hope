import SwiftUI
import SwiftData
import Combine
import UIKit
import HopeCore

/// Photo Booth (Settings > Models > Advanced; his request, 2026-12-08: "drop 5 prompts in, wait for them
/// to be made, then export the images and the data"). Up to five prompts are drawn one after another on
/// ONE load of the photo model he picks (the model stays in memory between prompts, so there is no extra
/// warm-up), all in one shape for the same reason. Before each prompt a seriously hot phone waits (at
/// most `PhotoBatch.maxHeatWait`, then the run stops and keeps what it has). When the last prompt is
/// drawn the photo model is let go; then the upscaler and touch-up run (if they're on for that model),
/// then every picture goes through the adult check, one model at a time. Only pictures that pass are kept
/// and exported. Nothing is posted in the chat, and his photo model setting is never changed.
@MainActor
@Observable
final class PhotoBoothRunner {
    static let shared = PhotoBoothRunner()

    enum Phase: Equatable {
        case idle
        case cooling(Int)
        case drawing(Int, Int)
        case finishing
        case checking(Int, Int)
        case done
        case stopped(String)
    }

    struct Shot: Identifiable {
        let index: Int
        let prompt: String
        let debugID: UUID?
        var note: String
        var kept: Bool
        var id: Int { index }
    }

    private(set) var phase: Phase = .idle
    private(set) var shots: [Shot] = []
    private(set) var runID: String?
    private(set) var runNote = ""
    private var task: Task<Void, Never>?

    var isRunning: Bool { task != nil }

    func stop() { task?.cancel() }

    func start(prompts: [String], kind: ImageModelSpec.Kind, shape: ImageShape,
               chat: ChatController, context: ModelContext, modelStore: ModelStore) {
        guard task == nil else { return }
        let list = PhotoBatch.cleaned(prompts)
        guard !list.isEmpty else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let run = formatter.string(from: Date())
        let spec = ImageModelCatalog.spec(kind)
        runID = run
        runNote = "Photo Booth run \(run): \(list.count) prompts, \(spec.displayName) [\(kind.rawValue)], \(shape.rawValue), one model load"
        shots = []
        phase = .drawing(1, list.count)
        EngineLog.add("Photo Booth: \(list.count) prompts on \(spec.displayName), \(shape.rawValue)")
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                self.task = nil
            }
            var drawn: [(index: Int, prompt: String, image: CGImage, id: UUID?)] = []
            var stopReason: String?
            prompts: for (offset, prompt) in list.enumerated() {
                let index = offset + 1
                // Heat rule: wait while the phone is seriously hot or worse; past the limit, stop.
                let waitStarted = Date()
                heat: while true {
                    switch PhotoBatch.heatStep(ModelStore.currentHeat, waited: Date().timeIntervalSince(waitStarted)) {
                    case .go: break heat
                    case .wait:
                        self.phase = .cooling(index)
                        try? await Task.sleep(for: .seconds(HeatPacing.checkEvery))
                        if Task.isCancelled { stopReason = "Stopped."; break prompts }
                    case .stop:
                        stopReason = "Stopped: the phone stayed hot for 30 minutes."
                        break prompts
                    }
                }
                self.phase = .drawing(index, list.count)
                let before = chat.lastDebugID
                do {
                    let (image, _) = try await chat.studioPicture(
                        scene: prompt, request: prompt, seed: nil, shape: shape,
                        fixedChatPhoto: FeatureFlags.chatPhotoFixOn, keepModelLoaded: true, modelKind: kind,
                        context: context, modelStore: modelStore
                    )
                    let id = chat.lastDebugID == before ? nil : chat.lastDebugID
                    PhotoDebugLog.update(id) { $0.batchRun = run; $0.batchIndex = index }
                    drawn.append((index, prompt, image, id))
                } catch {
                    let id = chat.lastDebugID == before ? nil : chat.lastDebugID
                    PhotoDebugLog.update(id) { $0.batchRun = run; $0.batchIndex = index }
                    if Task.isCancelled || error is CancellationError {
                        stopReason = "Stopped."
                        break prompts
                    }
                    self.shots.append(Shot(index: index, prompt: prompt, debugID: id,
                                           note: "Didn't draw: \(error.localizedDescription)", kept: false))
                }
            }
            // The photo model leaves memory before anything else loads.
            await ImageEngine.shared.unload()
            EngineLog.add("Photo Booth: photo model let go after \(drawn.count) pictures")

            // The upscaler and touch-up the chat would have run, now that the photo model is gone.
            self.phase = .finishing
            var finished: [(index: Int, prompt: String, image: CGImage, id: UUID?)] = []
            let touchUp = UserDefaults.standard.object(forKey: "faceTouchUp") as? Bool ?? true
            for item in drawn {
                var image = item.image
                if spec.sharpensWithUpscaler, UpscalerModel.isEnabled, UpscalerModel.isInstalled, !Task.isCancelled {
                    image = await UpscalerModel.sharpen(image)
                    PhotoDebugLog.update(item.id) { $0.upscaler = "on (after the batch)" }
                }
                if touchUp { image = PhotoFinish.apply(image, grain: !spec.illustrated) }
                PhotoDebugLog.update(item.id) { $0.touchUp = touchUp }
                finished.append((item.index, item.prompt, image, item.id))
            }

            // Every picture goes through the adult check; only those that pass are kept.
            for (number, item) in finished.enumerated() {
                self.phase = .checking(number + 1, finished.count)
                let verdict = await chat.adultGate(item.image, scene: item.prompt, request: item.prompt,
                                                   modelStore: modelStore, debugID: item.id)
                if case .pass = verdict {
                    PhotoDebugLog.saveImage(item.image, id: item.id)
                    self.shots.append(Shot(index: item.index, prompt: item.prompt, debugID: item.id, note: "Kept", kept: true))
                } else {
                    if let id = item.id { PhotoDebugLog.removeImage(id) }
                    self.shots.append(Shot(index: item.index, prompt: item.prompt, debugID: item.id,
                                           note: verdict.note, kept: false))
                }
            }
            self.shots.sort { $0.index < $1.index }
            self.phase = stopReason.map { .stopped($0) } ?? .done
            EngineLog.add("Photo Booth: finished, \(self.shots.filter(\.kept).count) of \(list.count) kept")
        }
    }

    /// The zip for this run: its photos (and their pictures that passed), the phone and settings lines,
    /// and the whole engine log.
    func makeZip(modelStore: ModelStore) throws -> URL {
        let run = runID ?? "none"
        let header = PhotoDiagnosticsExport.header(modelStore: modelStore, note: runNote)
        let entries = PhotoDebugLog.entries().filter { $0.batchRun == run }.sorted { ($0.batchIndex ?? 0) < ($1.batchIndex ?? 0) }
        return try PhotoDiagnosticsExport.makeZip(header: header, entries: entries, name: "booth")
    }
}

struct PhotoBoothView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @AppStorage("photoBoothPrompts") private var savedPrompts = ""
    @AppStorage("photoBoothShape") private var shapeRaw = ImageShape.square.rawValue
    @AppStorage("photoBoothModel") private var modelRaw = ""
    @State private var prompts: [String] = []
    @State private var shareFile: DiagnosticsFile?
    @State private var failure: String?
    @State private var heat = ModelStore.currentHeat
    @State private var charging = ModelStore.isCharging
    private let runner = PhotoBoothRunner.shared
    private let tick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    /// Photo models whose files are on the phone, his current one first.
    private var installedKinds: [ImageModelSpec.Kind] {
        let current = modelStore.imageSpec.kind
        let others = ImageModelSpec.Kind.allCases.filter { $0 != current && ModelStore.imageFilesPresent(ImageModelCatalog.spec($0)) }
        return [current] + others
    }

    private var kind: ImageModelSpec.Kind {
        let picked = ImageModelSpec.Kind(rawValue: modelRaw)
        return picked.flatMap { installedKinds.contains($0) ? $0 : nil } ?? modelStore.imageSpec.kind
    }

    private var shapes: [ImageShape] {
        let usable = modelStore.shapes.usable(kind, baseFolder: ModelStore.imageFolder(kind))
        return usable.contains(.square) ? usable : [.square] + usable
    }

    private var shape: ImageShape {
        let picked = ImageShape(rawValue: shapeRaw) ?? .square
        return shapes.contains(picked) ? picked : .square
    }

    var body: some View {
        Form {
            Section {
                Picker("Photo model", selection: Binding(get: { kind }, set: { modelRaw = $0.rawValue })) {
                    ForEach(installedKinds, id: \.self) { item in
                        Text(ImageModelCatalog.spec(item).displayName + (item == modelStore.imageSpec.kind ? " (in use)" : "")).tag(item)
                    }
                }
                Picker("Shape for all", selection: Binding(get: { shape }, set: { shapeRaw = $0.rawValue })) {
                    ForEach(shapes) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Setup")
            } footer: {
                Text("One model and one shape for the whole run, so the model loads once. Testing another model doesn't change the one she uses.")
            }
            Section {
                ForEach(prompts.indices, id: \.self) { index in
                    TextField("Prompt \(index + 1)", text: Binding(
                        get: { prompts[index] },
                        set: { prompts[index] = $0; save() }
                    ), axis: .vertical)
                    .lineLimit(1...4)
                }
                Button("Reset to the test set") {
                    prompts = PhotoBatch.defaultPrompts
                    save()
                }
            } header: {
                Text("Prompts (up to \(PhotoBatch.maxPrompts))")
            } footer: {
                Text("Default set: waist up, full body, face close-up, a room scene, and the first one again to see if her face and hair hold. Leave a line empty to skip it.")
            }
            Section {
                LabeledContent("Phone heat", value: PhotoDiagnostics.heatWord(heat).capitalized)
                if !charging {
                    Label("Best on the charger. Five photos take a while and warm the phone.", systemImage: "bolt.slash")
                        .font(.footnote).foregroundStyle(.orange)
                }
                if runner.isRunning {
                    Text(status).font(.callout)
                    Button("Stop", role: .destructive) { runner.stop() }
                } else {
                    Button {
                        runner.start(prompts: prompts, kind: kind, shape: shape, chat: chat, context: context, modelStore: modelStore)
                    } label: {
                        Label("Start Photo Booth", systemImage: "camera.aperture")
                    }
                    .disabled(PhotoBatch.cleaned(prompts).isEmpty || modelStore.imageState != .ready)
                    if case .idle = runner.phase {} else { Text(status).font(.callout).foregroundStyle(.secondary) }
                }
            } header: {
                Text("Run")
            } footer: {
                Text("Keep Hope open; the screen stays on while it runs. A seriously hot phone pauses it until it cools. Every picture still goes through the adult check, and only those that pass are kept.")
            }
            if !runner.shots.isEmpty {
                Section {
                    ForEach(runner.shots) { shot in
                        HStack(alignment: .top, spacing: 12) {
                            thumbnail(shot)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(shot.index). \(shot.prompt)").font(.caption).lineLimit(2)
                                Text(shot.note).font(.caption2).foregroundStyle(shot.kept ? Color.secondary : Color.orange)
                                if let entry = PhotoDebugLog.entry(shot.debugID) {
                                    Text("seed \(entry.seed.map(String.init) ?? "-") · ready \(entry.readySeconds.map { "\(Int($0)) s" } ?? "-") · total \(entry.totalSeconds.map { "\(Int($0)) s" } ?? "-")")
                                        .font(.caption2.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if !runner.isRunning {
                        Button {
                            exportZip()
                        } label: {
                            Label("Export images and data (zip)", systemImage: "square.and.arrow.up")
                        }
                    }
                } header: {
                    Text("Results")
                }
            }
        }
        .navigationTitle("Photo Booth")
        .onAppear {
            if prompts.isEmpty { prompts = loadPrompts() }
            heat = ModelStore.currentHeat
            charging = ModelStore.isCharging
        }
        .onReceive(tick) { _ in
            heat = ModelStore.currentHeat
            charging = ModelStore.isCharging
        }
        .sheet(item: $shareFile) { file in
            DiagnosticsShareSheet(url: file.url) { shareFile = nil }
        }
        .alert("Couldn't make the zip", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var status: String {
        switch runner.phase {
        case .idle: return ""
        case .cooling(let index): return "Waiting for the phone to cool before photo \(index)…"
        case .drawing(let index, let total):
            return "Photo \(index) of \(total)" + (chat.pictureStatus.map { " · \($0)" } ?? "")
        case .finishing: return "Finishing the pictures…"
        case .checking(let index, let total): return "Adult check \(index) of \(total)…"
        case .done: return "Done. \(runner.shots.filter(\.kept).count) of \(runner.shots.count) kept."
        case .stopped(let reason): return reason + " \(runner.shots.filter(\.kept).count) kept."
        }
    }

    @ViewBuilder
    private func thumbnail(_ shot: PhotoBoothRunner.Shot) -> some View {
        if shot.kept, let id = shot.debugID, let image = UIImage(contentsOfFile: PhotoDebugLog.imageURL(id).path) {
            Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 8))
        } else {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary).frame(width: 64, height: 64)
                .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
        }
    }

    private func loadPrompts() -> [String] {
        guard let data = savedPrompts.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data), !list.isEmpty else {
            return PhotoBatch.defaultPrompts
        }
        return Array((list + Array(repeating: "", count: PhotoBatch.maxPrompts)).prefix(PhotoBatch.maxPrompts))
    }

    private func save() {
        if let data = try? JSONEncoder().encode(prompts), let text = String(data: data, encoding: .utf8) { savedPrompts = text }
    }

    private func exportZip() {
        do {
            shareFile = DiagnosticsFile(url: try runner.makeZip(modelStore: modelStore))
        } catch {
            failure = error.localizedDescription
        }
    }
}

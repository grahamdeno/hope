import SwiftUI
import UIKit
import HopeCore

/// The photo diagnostics zip (his request, 2026-12-08: "I'm tired of chasing screenshots"). One tap in
/// Settings > Models > Advanced (or Photo prompts, or the photo test batch) gathers everything needed to
/// debug her photos into one zip and opens the share sheet, only when he taps it:
/// - report.txt: build, phone, heat, photo model and its release, shape packs and whether iOS has prepared
///   them, every photo setting, then each recent photo (model, LoRA, size, steps, guidance, sampler, seed,
///   start image and strength, face/hand passes, upscaler, load and draw time, heat, adult check, prompt
///   and negative).
/// - photos.json: the same photos as data.
/// - engine-log.txt: the picture engine log (load times, "first time" loads, reused models, cache copies).
/// - images/: the pictures, only those whose adult check ran and passed.
/// Never his GitHub token, chat text or anything else. The zip is a temporary file, deleted when the
/// share sheet closes.
enum PhotoDiagnosticsExport {
    /// "1.0 (127)": the app version and the TestFlight build number.
    static var buildLine: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private static var deviceModel: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func onOff(_ key: String, default value: Bool = true) -> String {
        (UserDefaults.standard.object(forKey: key) as? Bool ?? value) ? "on" : "off"
    }

    /// The phone, the photo model and the photo settings, as label/value lines.
    @MainActor
    static func header(modelStore: ModelStore, note: String? = nil) -> [(String, String)] {
        var lines: [(String, String)] = []
        lines.append(("Exported", ISO8601DateFormatter().string(from: Date())))
        if let note { lines.append(("About", note)) }
        lines.append(("Build", buildLine))
        lines.append(("Phone", "\(deviceModel), iOS \(UIDevice.current.systemVersion)"))
        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = UIDevice.current.batteryLevel
        lines.append(("Heat now", PhotoDiagnostics.heatWord(ModelStore.currentHeat)))
        lines.append(("Charging", ModelStore.isCharging ? "yes" : "no"))
        lines.append(("Battery", battery < 0 ? "unknown" : "\(Int(battery * 100))%"))
        lines.append(("Low Power Mode", ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off"))
        if let free = try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage {
            lines.append(("Free space", ByteCountFormatter.string(fromByteCount: free, countStyle: .file)))
        }
        let spec = modelStore.imageSpec
        lines.append(("Photo model", "\(spec.displayName) [\(spec.kind.rawValue)]"))
        lines.append(("Photo model state", "\(modelStore.imageState)"))
        lines.append(("Photo model files present", ModelStore.imageFilesPresent(spec) ? "yes" : "no"))
        lines.append(("Release installed", releaseLine(spec.kind)))
        lines.append(("Her character model in this build", "\(CharacterModel.tag) (trigger \(CharacterModel.trigger))"))
        lines.append(("Her LoRA", loraLine(spec.kind)))
        lines.append(("Base steps / guidance", "\(spec.stepCount) / \(String(format: "%.1f", spec.guidanceScale))"))
        lines.append(("Sampler", samplerLine(spec)))
        let base = modelStore.imageFolder
        let shapes = modelStore.shapes.usable(spec.kind, baseFolder: base).map { shape -> String in
            guard let folder = modelStore.shapes.folder(spec.kind, shape, baseFolder: base) else { return "\(shape.rawValue): no folder" }
            return "\(shape.rawValue) \(SpecializationRecord.isPrepared(folder: folder) ? "prepared" : "NOT prepared (next load is the long one)")"
        }
        lines.append(("Shapes", shapes.isEmpty ? "square only" : shapes.joined(separator: "; ")))
        lines.append(("Loaded before on this install", UserDefaults.standard.bool(forKey: "imageLoaded.\(spec.kind.rawValue)") ? "yes" : "no"))
        lines.append(("More detail (28 steps)", onOff("photoMoreSteps")))
        lines.append(("Face detail pass", onOff("faceDetail")))
        lines.append(("Hand detail pass", onOff("handDetail")))
        lines.append(("Sharper photos (upscaler)", onOff("photoUpscale") + (UpscalerModel.isInstalled ? ", downloaded" : ", not downloaded")
                      + (spec.sharpensWithUpscaler ? "" : "; skipped on photo-real models")))
        lines.append(("Face touch-up", onOff("faceTouchUp")))
        lines.append(("Check each photo", onOff("chatPhotoCheck", default: false)))
        lines.append(("Photo style", UserDefaults.standard.string(forKey: "imageStyle") ?? "default"))
        lines.append(("Look kept (same seed)", UserDefaults.standard.bool(forKey: "lookSeedKept") ? "yes" : "no"))
        lines.append(("Chat photo recipe", FeatureFlags.chatPhotoFixOn ? "on" : "off"))
        lines.append(("Vision model", modelStore.visionURLs != nil ? "on the phone" : "not downloaded"))
        lines.append(("Face age model", AgeModel.isInstalled ? "on the phone" : "not downloaded"))
        lines.append(("Picture engine", ImageEngine.shared.activity.statusLine() ?? "free"))
        return lines
    }

    static func releaseLine(_ kind: ImageModelSpec.Kind) -> String {
        switch kind {
        case .character: UserDefaults.standard.string(forKey: CharacterModel.installedTagKey) ?? "unknown"
        case .privateModel: UserDefaults.standard.string(forKey: "privateModelTag") ?? "unknown"
        default: "public model"
        }
    }

    static func loraLine(_ kind: ImageModelSpec.Kind) -> String {
        kind == .character ? CharacterModel.mergedLoRA : "none (\(kind.rawValue) has no LoRA merged in)"
    }

    static func samplerLine(_ spec: ImageModelSpec) -> String {
        "DPM-Solver++ multistep" + (spec.karras ? ", Karras" : "")
    }

    /// Builds the zip in the temporary folder. `entries` are the photos to put in (newest first).
    static func makeZip(header: [(String, String)], entries: [PhotoDebugEntry], name: String) throws -> URL {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        // Old exports left behind (the app closed with the sheet open) go first.
        for old in (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("hope-photo-diagnostics") {
            try? fm.removeItem(at: old)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let folder = tmp.appending(path: "hope-photo-diagnostics-\(name)-\(stamp)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.complete])
        defer { try? fm.removeItem(at: folder) }
        let imagesFolder = folder.appending(path: "images", directoryHint: .isDirectory)
        try fm.createDirectory(at: imagesFolder, withIntermediateDirectories: true)

        var images: [UUID: String] = [:]
        for (offset, entry) in entries.enumerated() where entry.adultCheckPassed {
            let source = PhotoDebugLog.imageURL(entry.id)
            guard fm.fileExists(atPath: source.path) else { continue }
            let fileName = PhotoDiagnostics.imageName(entry, number: offset + 1)
            if (try? fm.copyItem(at: source, to: imagesFolder.appending(path: fileName))) != nil {
                images[entry.id] = "images/" + fileName
            }
        }
        let report = PhotoDiagnostics.report(header: header, entries: entries, images: images)
        try Data(report.utf8).write(to: folder.appending(path: "report.txt"), options: .completeFileProtection)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(entries).write(to: folder.appending(path: "photos.json"), options: .completeFileProtection)
        let log = EngineLog.lines.joined(separator: "\n")
        try Data(log.utf8).write(to: folder.appending(path: "engine-log.txt"), options: .completeFileProtection)

        // The system zips a folder when it is read "for uploading" (no third-party code).
        let zip = tmp.appending(path: folder.lastPathComponent + ".zip")
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinatorError) { zipped in
            do { try fm.copyItem(at: zipped, to: zip) } catch { copyError = error }
        }
        if let error = coordinatorError ?? copyError { throw error }
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: zip.path)
        return zip
    }
}

/// "Send photo diagnostics": builds the zip of the recent photos and opens the share sheet.
struct PhotoDiagnosticsShareButton: View {
    @Environment(ModelStore.self) private var modelStore
    var compact = false
    @State private var shareFile: DiagnosticsFile?
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        Button {
            export()
        } label: {
            if working {
                ProgressView()
            } else if compact {
                Image(systemName: "square.and.arrow.up")
            } else {
                Label("Send photo diagnostics", systemImage: "square.and.arrow.up")
            }
        }
        .disabled(working)
        .accessibilityLabel("Send photo diagnostics")
        .sheet(item: $shareFile) { file in
            DiagnosticsShareSheet(url: file.url) { shareFile = nil }
        }
        .alert("Couldn't make the zip", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func export() {
        working = true
        let header = PhotoDiagnosticsExport.header(modelStore: modelStore, note: "Recent photos")
        Task.detached(priority: .userInitiated) {
            let result = Result { try PhotoDiagnosticsExport.makeZip(header: header, entries: PhotoDebugLog.entries(), name: "recent") }
            await MainActor.run {
                working = false
                switch result {
                case .success(let url): shareFile = DiagnosticsFile(url: url)
                case .failure(let error): failure = error.localizedDescription
                }
            }
        }
    }
}

/// A file for `.sheet(item:)`.
struct DiagnosticsFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The system share sheet for the diagnostics zip. "Save to Photos" is left out. The zip is deleted
/// when the sheet closes.
struct DiagnosticsShareSheet: UIViewControllerRepresentable {
    let url: URL
    let done: () -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.excludedActivityTypes = [.saveToCameraRoll, .assignToContact, .addToReadingList]
        let file = url
        controller.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: file)
            done()
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

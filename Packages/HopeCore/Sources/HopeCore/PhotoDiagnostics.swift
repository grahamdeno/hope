import Foundation

/// One photo as it went to the image model, plus what happened to it, for diagnosing photo problems
/// (Settings > Models > Advanced). Kept on the phone only; it leaves only in the diagnostics zip he
/// shares himself. Fields added after the first version are optional, so older saved entries still read.
public struct PhotoDebugEntry: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var date = Date()
    public let model: String
    public let framing: String
    public let request: String
    public let prompt: String
    public let negative: String
    public let start: String
    public let steps: Int
    public let size: Int

    // Added with the diagnostics export.
    public var seed: UInt32?
    public var guidance: Float?
    public var sampler: String?
    /// The model kind ("character", "privateModel", ...), its folder (square or a shape pack) and the
    /// release tag installed for it.
    public var kind: String?
    public var folder: String?
    public var release: String?
    /// What is merged into the model (her LoRA and its strength), or "none".
    public var lora: String?
    public var width: Int?
    public var height: Int?
    public var referenceStrength: Float?
    public var faceDetail: Bool?
    public var handDetail: Bool?
    public var upscaler: String?
    public var touchUp: Bool?
    public var firstLoad: Bool?
    public var heatBefore: String?
    public var heatAfter: String?
    /// Seconds from the render call to the first step (model load), and to the finished picture.
    public var readySeconds: Double?
    public var totalSeconds: Double?
    public var outcome: String?
    public var adultCheck: String?
    public var build: String?
    /// Set for photos drawn by the batch test: its run id and the prompt's place in it (1...5).
    public var batchRun: String?
    public var batchIndex: Int?

    public init(model: String, framing: String, request: String, prompt: String, negative: String,
                start: String, steps: Int, size: Int) {
        self.model = model
        self.framing = framing
        self.request = request
        self.prompt = prompt
        self.negative = negative
        self.start = start
        self.steps = steps
        self.size = size
    }

    /// True only when the adult check ran on this photo and passed. Only those pictures go in a zip.
    public var adultCheckPassed: Bool { adultCheck == PhotoDiagnostics.passed }
}

public enum PhotoDiagnostics {
    /// The adult check's recorded answer when the photo was kept.
    public static let passed = "passed"

    /// Heat words as iOS reports them.
    public static func heatWord(_ heat: ModelUpdates.Heat) -> String {
        switch heat {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        }
    }

    /// The file name of a photo's picture inside the zip.
    public static func imageName(_ entry: PhotoDebugEntry, number: Int) -> String {
        if let index = entry.batchIndex { return String(format: "batch-%d.jpg", index) }
        return String(format: "photo-%02d.jpg", number)
    }

    /// One photo as plain text, every field on its own line, so it reads well pasted into a chat.
    public static func text(_ entry: PhotoDebugEntry, number: Int, imageFile: String?) -> String {
        func seconds(_ value: Double?) -> String { value.map { String(format: "%.0f s", $0) } ?? "-" }
        func yesNo(_ value: Bool?) -> String { value.map { $0 ? "on" : "off" } ?? "-" }
        var lines: [String] = []
        let stamp = ISO8601DateFormatter().string(from: entry.date)
        var title = "#\(number)  \(stamp)"
        if let index = entry.batchIndex { title += "  (batch photo \(index))" }
        lines.append(title)
        lines.append("Model: \(entry.model)" + (entry.kind.map { " [\($0)]" } ?? ""))
        if let release = entry.release { lines.append("Release: \(release)") }
        if let folder = entry.folder { lines.append("Folder: \(folder)") }
        lines.append("LoRA: \(entry.lora ?? "-")")
        lines.append("Size: " + ((entry.width).map { "\($0) x \(entry.height ?? $0)" } ?? "\(entry.size) px"))
        lines.append("Steps: \(entry.steps)  Guidance: \(entry.guidance.map { String(format: "%.1f", $0) } ?? "-")  Sampler: \(entry.sampler ?? "-")  Seed: \(entry.seed.map(String.init) ?? "-")")
        lines.append("Framing: \(entry.framing)")
        lines.append("Start: \(entry.start)")
        if let strength = entry.referenceStrength { lines.append("Start image strength: \(String(format: "%.2f", strength))") }
        lines.append("Face detail: \(yesNo(entry.faceDetail))  Hand detail: \(yesNo(entry.handDetail))  Touch-up: \(yesNo(entry.touchUp))")
        lines.append("Upscaler: \(entry.upscaler ?? "-")")
        lines.append("First load: \(entry.firstLoad.map { $0 ? "yes" : "no" } ?? "-")  Ready after: \(seconds(entry.readySeconds))  Total: \(seconds(entry.totalSeconds))")
        lines.append("Heat: \(entry.heatBefore ?? "-") -> \(entry.heatAfter ?? "-")")
        lines.append("Outcome: \(entry.outcome ?? "-")")
        lines.append("Adult check: \(entry.adultCheck ?? "not run")")
        if let build = entry.build { lines.append("Build: \(build)") }
        lines.append("Image: \(imageFile ?? "not included")")
        if !entry.request.isEmpty { lines.append("Asked: \(entry.request)") }
        lines.append("Prompt: \(entry.prompt)")
        lines.append("Negative: \(entry.negative)")
        return lines.joined(separator: "\n")
    }

    /// The whole report: the phone and settings lines first, then every photo, newest first.
    public static func report(header: [(String, String)], entries: [PhotoDebugEntry], images: [UUID: String]) -> String {
        var parts: [String] = ["Hope photo diagnostics", ""]
        for (key, value) in header { parts.append("\(key): \(value)") }
        parts.append("")
        parts.append("Photos (\(entries.count), newest first)")
        parts.append(String(repeating: "-", count: 40))
        for (offset, entry) in entries.enumerated() {
            parts.append(text(entry, number: offset + 1, imageFile: images[entry.id]))
            parts.append("")
        }
        return parts.joined(separator: "\n")
    }
}

/// The batch test (Settings > Models > Advanced > Photo test batch): up to five prompts drawn one after
/// another on one load of the photo model, then exported with the diagnostics.
public enum PhotoBatch {
    public static let maxPrompts = 5

    /// The default set: plain waist-up, full body, face close-up, a room scene, and the first one again
    /// (a new seed), to see whether her face and hair hold from photo to photo.
    public static let defaultPrompts = [
        "waist-up photo of her in a gray sweater, soft smile, looking at the camera, living room, daylight",
        "full body photo of her standing in a park, jeans and a white t-shirt, afternoon sun",
        "close-up of her face, natural makeup, looking at the camera, soft window light",
        "photo of her sitting on a couch in a cozy room with plants and a lamp, evening light",
        "waist-up photo of her in a gray sweater, soft smile, looking at the camera, living room, daylight",
    ]

    /// Trimmed, blank lines dropped, at most `maxPrompts`.
    public static func cleaned(_ prompts: [String]) -> [String] {
        Array(prompts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(maxPrompts))
    }

    /// The longest the batch waits for a hot phone before it stops (what's drawn so far is kept).
    public static let maxHeatWait: TimeInterval = 30 * 60

    public enum HeatStep: Equatable { case go, wait, stop }

    /// Before each photo: a serious or critical phone waits, and past `maxHeatWait` the batch stops.
    public static func heatStep(_ heat: ModelUpdates.Heat, waited: TimeInterval) -> HeatStep {
        guard heat >= .serious else { return .go }
        return waited < maxHeatWait ? .wait : .stop
    }
}

import Foundation

/// Why a Studio caption button can't run right now (build 18). The buttons never sit disabled
/// without a reason: each block is shown, with a one-tap fix where there is one. Making the picture
/// needs only the picture model; "Let her write it" needs her chat model (Lexi or a hosted one; a
/// hosted model that's downloaded but not chosen changes nothing) or, for his own photo, the vision model.
public enum StudioReadiness {
    public enum Model: Equatable, Sendable {
        case ready, missing, checking
        case downloading(Double)
        case failed(String)
    }

    public enum Block: Equatable, Sendable {
        case describe
        case pictureModel(Model)
        case chatModel
        case visionModel
        case busy(String)
    }

    public static func generate(description: String, picture: Model, busy: String?) -> Block? {
        if let busy { return .busy(busy) }
        if picture != .ready { return .pictureModel(picture) }
        if description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .describe }
        return nil
    }

    public static func write(imported: Bool, description: String, chatReady: Bool, visionReady: Bool, busy: String?) -> Block? {
        if let busy { return .busy(busy) }
        if !chatReady { return .chatModel }
        if imported { return visionReady ? nil : .visionModel }
        if description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .describe }
        return nil
    }

    public static func message(_ block: Block) -> String {
        switch block {
        case .describe: return "Describe the photo first (the box above): framing, outfit, setting, pose."
        case .busy(let what): return "She's \(what). This works again when she's done, or tap Stop."
        case .chatModel: return "Her chat model isn't on this phone yet."
        case .visionModel: return "To have her look at your photo, download \"Seeing your photos\"."
        case .pictureModel(let state):
            switch state {
            case .downloading(let f): return "The picture model is downloading (\(Int(f * 100))%). This works when it's done."
            case .checking: return "The picture model is being checked. This works in a moment."
            case .failed(let why): return "The picture model isn't working: \(why)"
            case .missing, .ready: return "The picture model isn't on this phone yet."
            }
        }
    }

    /// Whether the fix is one tap: a download (or a retry).
    public static func offersDownload(_ block: Block) -> Bool {
        switch block {
        case .chatModel, .visionModel: true
        case .pictureModel(let state): state == .missing || { if case .failed = state { return true } else { return false } }()
        default: false
        }
    }
}

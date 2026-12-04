import Foundation

/// What one of her photos showed, kept on its message so the next photo can follow on from it:
/// the same setting, outfit, hair, style and lighting, changing only what he asks for (build 14).
public struct SceneState: Codable, Sendable, Equatable {
    public var scene: String
    public var request: String
    public var setting: String?
    public var outfit: String?
    public var hair: String?
    public var lighting: String?
    public var pose: String?
    public var framing: String
    public var style: String
    public var seed: UInt32
    public var width: Int
    public var height: Int
    public var model: String
    public var roomID: UUID?

    public init(scene: String, request: String, framing: String, style: String, seed: UInt32, width: Int, height: Int,
                model: String, roomID: UUID? = nil) {
        self.scene = scene
        self.request = request
        self.framing = framing
        self.style = style
        self.seed = seed
        self.width = width
        self.height = height
        self.model = model
        self.roomID = roomID
        // Her photo line's crop/view/people block (`PhotoSlots`) is not part of what the photo showed.
        let pieces = SceneState.pieces(PhotoSlots.decode(scene).scene)
        // A pose piece ("sitting on a stool") is a setting only when it names a place.
        setting = pieces.first { SceneState.has($0, SceneState.settingPattern) && !SceneState.has($0, SceneState.outfitPattern)
            && (!SceneState.has($0, SceneState.posePattern) || SceneState.has($0, SceneState.placePattern)) }
        outfit = SceneState.first(pieces, SceneState.outfitPattern)
        hair = SceneState.first(pieces, SceneState.hairPattern)
        lighting = SceneState.first(pieces, SceneState.lightingPattern)
        pose = SceneState.first(pieces, SceneState.posePattern)
    }

    public enum Slot: String, CaseIterable, Sendable { case setting, outfit, hair, lighting, pose }

    public func value(_ slot: Slot) -> String? {
        switch slot {
        case .setting: setting
        case .outfit: outfit
        case .hair: hair
        case .lighting: lighting
        case .pose: pose
        }
    }

    static let settingPattern = "\\b(in|at|inside|outside) (the|a|an|my|her|his|our) (?!(dress|skirt|shirt|t-shirt|blouse|sweater|hoodie|jacket|coat|top|suit|robe|bikini|swimsuit|pair)\\b)|\\b(room|kitchen|bedroom|beach|park|garden|balcony|street|cafe|café|office|studio|forest|pool|window|couch|sofa|bed|bathroom|car|city|mountain|lake|terrace|library|bar|restaurant)\\b"
    static let placePattern = "\\b(room|kitchen|bedroom|beach|park|garden|balcony|street|cafe|café|office|studio|forest|pool|window|bathroom|car|city|mountain|lake|terrace|library|bar|restaurant)\\b"
    static let outfitPattern = "\\b(wearing|dressed in|outfit|dress|skirt|jeans|shirt|t-shirt|blouse|sweater|hoodie|jacket|coat|top|shorts|leggings|suit|uniform|pajamas|robe|bikini|swimsuit|lingerie|heels|boots|sneakers)\\b"
    static let hairPattern = "\\b(hair|ponytail|braid|braids|bun|curls|bangs|updo)\\b"
    static let lightingPattern = "\\b(light|lighting|lit|sunlight|daylight|sunset|sunrise|golden hour|candle|candlelight|neon|lamp|moonlight|shadows|glow)\\b"
    static let posePattern = "\\b(standing|sitting|seated|lying|leaning|kneeling|walking|stretching|crouching|reclining|posing|looking|turned|arms|hands|legs crossed|cross-legged)\\b"

    static func pieces(_ scene: String) -> [String] {
        scene.split(whereSeparator: { ",;.".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func has(_ text: String, _ pattern: String) -> Bool {
        text.lowercased().range(of: pattern, options: .regularExpression) != nil
    }

    static func first(_ pieces: [String], _ pattern: String) -> String? {
        pieces.first { has($0, pattern) }
    }

    /// One line for her context: what her last photo showed (never shown to him).
    public var summary: String {
        var parts = [scene]
        if !request.isEmpty { parts.append("he had asked: \(request)") }
        return parts.joined(separator: "; ")
    }
}

/// How his message relates to her last photo.
public enum PhotoContinuity {
    public enum Intent: Equatable, Sendable {
        /// He's asking or talking about the last photo ("in that one", "what's in that photo").
        case aboutLast
        /// The last photo again with a change ("same but...", "that one again but...", "now in red").
        case edit
        /// Explicitly something new ("a different photo", "somewhere else", "new outfit and place").
        case fresh
        /// Nothing about the last photo.
        case none
    }

    static let referencePattern = "\\b(that|this|the last|your last|the previous|the same) (photo|pic|picture|selfie|shot|one|image)\\b|\\bin (that|this|it)\\b|\\bthe photo you (just )?sent\\b|\\b(same|that one) (photo|pic|picture|shot|one)?\\s*(again|but)\\b"
    /// Only words that point at the last photo. "Now in the shower" or "change your outfit" is a new photo, not an
    /// edit of the last one (reading those as edits redrew the same picture in a new style).
    static let editPattern = "\\b(same|that one|this one|that photo|that pic|it) (but|again but|again with|only|except)\\b|\\bsame (photo|pic|picture|shot|thing|outfit|place|pose)\\b.*\\b(but|with|in|now)\\b|\\b(do|take) (it|that) again\\b|^\\s*(but|now) (with|wearing)\\b|^\\s*but in\\b"
    static let freshPattern = "\\b(something|somewhere|someplace) (new|different|else)\\b|\\b(new|different|another|fresh) (scene|place|setting|location|photo shoot|look|outfit and)\\b|\\b(start over|start fresh|from scratch|change everything|completely different|totally different)\\b|\\bdifferent (photo|pic|picture)\\b"

    static func has(_ text: String, _ pattern: String) -> Bool {
        text.lowercased().replacingOccurrences(of: "’", with: "'").range(of: pattern, options: .regularExpression) != nil
    }

    /// Reads his message. Only meaningful when she has sent a photo recently.
    public static func intent(_ text: String, hasLastPhoto: Bool) -> Intent {
        guard hasLastPhoto else { return .none }
        if has(text, freshPattern) { return .fresh }
        if has(text, editPattern) { return .edit }
        if has(text, referencePattern) { return .aboutLast }
        return .none
    }

    /// A photo follows on from the last one only when he points at it ("that one but...", "same photo but...",
    /// "in that one"). Every other photo is drawn fresh: carrying the last photo over by default gave him the same
    /// picture again and again.
    public static let window: TimeInterval = 6 * 3600
    public static let messageWindow = 30

    public static func followsOn(intent: Intent, lastAt: Date?, now: Date, messagesSince: Int) -> Bool {
        guard lastAt != nil else { return false }
        return intent == .edit || intent == .aboutLast
    }

    /// Image-to-image strength from the chain's first photo, for an edit only (moderate; 0 = same
    /// picture, 1 = ignores it).
    public static func strength(_ intent: Intent) -> Float { 0.5 }

    /// Which photo's pixels a new photo starts from (t136u). Only when he points at the last photo
    /// ("that photo", "same but...") and then always the first photo of that chain, never an
    /// output made from another output: feeding outputs back in compounded their flaws (freckles,
    /// then spots, then splotches). Everything else is drawn fresh from text; the outfit, setting
    /// and style carry over as words (merge) and the seed stays in the same family.
    /// `lastRoot` is the chain's first photo when the last photo was itself an edit.
    public static func startImage(intent: Intent, lastID: UUID, lastRoot: UUID?) -> UUID? {
        guard intent == .edit || intent == .aboutLast else { return nil }
        return lastRoot ?? lastID
    }

    /// A follow-on photo's seed: next in the last one's family, so it's a new picture, not a near copy.
    public static func followOnSeed(_ previous: UInt32) -> UInt32 {
        let next = previous &+ 7919
        return next == 0 ? 1 : next
    }

    /// The slots his words change: anything he names isn't carried over.
    public static func changed(by request: String) -> Set<SceneState.Slot> {
        var slots = Set<SceneState.Slot>()
        let text = request.lowercased()
        if SceneState.has(text, SceneState.placePattern) || has(text, "\\b(somewhere|place|outside|inside|indoors|outdoors|go to|at the|in the)\\b") { slots.insert(.setting) }
        if SceneState.has(text, SceneState.outfitPattern) || has(text, "\\b(wear|outfit|clothes|dressed|change into)\\b") { slots.insert(.outfit) }
        if SceneState.has(text, SceneState.hairPattern) { slots.insert(.hair) }
        if SceneState.has(text, SceneState.lightingPattern) || has(text, "\\b(night|day|dark|bright)\\b") { slots.insert(.lighting) }
        if SceneState.has(text, SceneState.posePattern) || has(text, "\\b(pose|turn|sit|stand|lie|lean|kneel|walk|stretch|from behind|from the side)\\b") { slots.insert(.pose) }
        return slots
    }

    /// The next scene: her new description, plus whatever the last photo had that the new one
    /// doesn't mention and he didn't ask to change (so the setting, outfit, hair and light carry over).
    public static func merge(previous: SceneState, scene: String, request: String) -> String {
        let fresh = SceneState(scene: scene, request: request, framing: previous.framing, style: previous.style,
                               seed: previous.seed, width: previous.width, height: previous.height, model: previous.model)
        let changed = changed(by: request)
        // The new photo's own crop/view/people block stays at the front; only the description is merged.
        let (slots, description) = PhotoSlots.decode(scene)
        var out = description.trimmingCharacters(in: .whitespacesAndNewlines)
        for slot in [SceneState.Slot.setting, .outfit, .hair, .lighting] where fresh.value(slot) == nil && !changed.contains(slot) {
            if let kept = previous.value(slot), !out.lowercased().contains(kept.lowercased()) {
                out += (out.isEmpty ? "" : ", ") + kept
            }
        }
        return slots.encode(onto: out)
    }

    /// Added to the photo instruction when the photo follows on from the last one.
    public static func instruction(previous: SceneState, intent: Intent) -> String {
        let keep = SceneState.Slot.allCases.compactMap { slot in previous.value(slot).map { "\(slot.rawValue): \($0)" } }
        var text = "Your last photo showed: \(previous.scene)."
        if !keep.isEmpty { text += " (" + keep.joined(separator: "; ") + ".)" }
        switch intent {
        case .edit:
            text += " He wants that same photo with a change: keep everything from it the same and change only what he asks for."
        default:
            text += " This photo follows on from it: keep the same setting, outfit, hair, style and lighting, and change only what he asks for or what the chat implies (a new pose, for example)."
        }
        return text
    }

    /// For her chat context, so she can talk about the last photo when he brings it up.
    public static func contextLine(_ state: SceneState, minutesAgo: Int, intent: Intent) -> String {
        let when = minutesAgo < 2 ? "just now" : minutesAgo < 90 ? "\(minutesAgo) minutes ago" : "earlier"
        var line = "The last photo you sent him (\(when)) showed: \(state.summary)."
        if intent == .aboutLast || intent == .edit {
            line += " When he says \"that photo\" or \"that one\", he means this photo."
        }
        return line
    }
}

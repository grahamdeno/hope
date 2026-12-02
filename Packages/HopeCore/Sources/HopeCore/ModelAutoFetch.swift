import Foundation

/// Which model a build should fetch on its own, one at a time. Nothing in this list changes the
/// photo model he is using. Her character model is the fixed release `illustrated-v2-char`. The
/// private "latest" release is not fetched here: that release does not have her character look,
/// and installing it would switch the photo model.
///
/// The app runs a step only while Hope is open. Downloads stay resumable (a partial file, or a
/// background transfer). Warmup is a separate step the app runs in the foreground and then unloads;
/// it is not started in the background, because that time is too short and leaving the app pauses
/// image work.
public enum ModelAutoFetch {
    public static let characterTag = CharacterModel.tag

    public enum Step: Equatable, Sendable {
        /// The chat model from the first-run download, if it is not on the phone yet.
        case chatBase
        /// Missing files of the photo model he is already using. Does not switch models.
        case currentPhoto
        /// The hosted chat model Settings already points at, if its file is missing.
        case hostedChat(String)
        /// The small draft model, only when faster replies is on. Not loaded beside the chat model.
        case draft
        /// Her character model, saved beside the photo model he is using. Does not switch to it.
        case character
        /// Portrait and landscape packs for the photo model he is using.
        case shapePacks
        case vision
        /// A broken private model he is already using, replaced in place. Not a switch onto it.
        case repairPrivate
        case warmPhoto
        case warmChat
        case warmVision
    }

    public struct Inventory: Equatable, Sendable {
        public var chatReady: Bool
        public var photoReady: Bool
        public var activePhoto: String
        public var hostedID: String?
        public var hostedReady: Bool
        public var draftWanted: Bool
        public var draftReady: Bool
        public var characterReady: Bool
        public var shapePacksReady: Bool
        public var visionReady: Bool
        public var photoWarmed: Bool
        public var chatWarmed: Bool
        public var visionWarmed: Bool
        /// The private model on the phone is a broken release. Acted on only when it is the one in use.
        public var repairPrivate: Bool

        public init(chatReady: Bool = true, photoReady: Bool = true, activePhoto: String = "character",
                    hostedID: String? = nil, hostedReady: Bool = true, draftWanted: Bool = false,
                    draftReady: Bool = true, characterReady: Bool = true, shapePacksReady: Bool = true,
                    visionReady: Bool = true, photoWarmed: Bool = true, chatWarmed: Bool = true,
                    visionWarmed: Bool = true, repairPrivate: Bool = false) {
            self.chatReady = chatReady
            self.photoReady = photoReady
            self.activePhoto = activePhoto
            self.hostedID = hostedID
            self.hostedReady = hostedReady
            self.draftWanted = draftWanted
            self.draftReady = draftReady
            self.characterReady = characterReady
            self.shapePacksReady = shapePacksReady
            self.visionReady = visionReady
            self.photoWarmed = photoWarmed
            self.chatWarmed = chatWarmed
            self.visionWarmed = visionWarmed
            self.repairPrivate = repairPrivate
        }

        /// Marks `step` done. The photo model in use is left as it was.
        public func advanced(_ step: Step) -> Inventory {
            var next = self
            switch step {
            case .chatBase: next.chatReady = true
            case .currentPhoto: next.photoReady = true
            case .hostedChat: next.hostedReady = true
            case .draft: next.draftReady = true
            case .character: next.characterReady = true
            case .shapePacks: next.shapePacksReady = true
            case .vision: next.visionReady = true
            case .repairPrivate: next.repairPrivate = false
            case .warmPhoto: next.photoWarmed = true
            case .warmChat: next.chatWarmed = true
            case .warmVision: next.visionWarmed = true
            }
            return next
        }
    }

    /// The next model to fetch or warm. Nil when the switch is off, or when nothing is missing.
    public static func next(_ inventory: Inventory, enabled: Bool) -> Step? {
        guard enabled else { return nil }
        if inventory.repairPrivate, inventory.activePhoto == "private" { return .repairPrivate }
        if !inventory.chatReady { return .chatBase }
        if !inventory.photoReady { return .currentPhoto }
        if let id = inventory.hostedID, !inventory.hostedReady { return .hostedChat(id) }
        if inventory.draftWanted, !inventory.draftReady { return .draft }
        if !inventory.characterReady { return .character }
        if !inventory.shapePacksReady { return .shapePacks }
        if !inventory.visionReady { return .vision }
        if !inventory.photoWarmed { return .warmPhoto }
        if !inventory.chatWarmed { return .warmChat }
        if inventory.visionReady, !inventory.visionWarmed { return .warmVision }
        return nil
    }

    /// Every step, in order. The active photo model is the same at the end as at the start.
    public static func queue(_ inventory: Inventory, enabled: Bool) -> [Step] {
        var current = inventory
        var steps: [Step] = []
        while let step = next(current, enabled: enabled), steps.count < 16 {
            steps.append(step)
            current = current.advanced(step)
        }
        return steps
    }
}

import Foundation

/// In-app switches Graham can turn off without a new build. Each defaults on.
enum FeatureFlags {
    /// Fixed chat-photo recipe and the one redraw. Off uses the previous chat photos.
    static let chatPhotoFix = "chatPhotoFix"
    /// Download and warm models a build points at. Off leaves downloads as they were.
    static let autoModelPrep = "autoModelPrep"
    /// Studio > Erotic literature. Off hides the tool. Stories already on the phone stay there.
    static let eroticLiterature = "eroticLiterature"

    static func on(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    static var chatPhotoFixOn: Bool { on(chatPhotoFix) }
    static var autoModelPrepOn: Bool { on(autoModelPrep) }
    static var eroticLiteratureOn: Bool { on(eroticLiterature) }
}

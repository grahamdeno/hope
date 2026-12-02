import Foundation

/// In-app switches Graham can turn off without a new build. Both default on.
enum FeatureFlags {
    /// Fixed chat-photo recipe and the one redraw. Off uses the previous chat photos.
    static let chatPhotoFix = "chatPhotoFix"
    /// Download and warm models a build points at. Off leaves downloads as they were.
    static let autoModelPrep = "autoModelPrep"

    static func on(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    static var chatPhotoFixOn: Bool { on(chatPhotoFix) }
    static var autoModelPrepOn: Bool { on(autoModelPrep) }
}

import Foundation

/// In-app switches Graham can turn off without a new build. Each defaults on.
enum FeatureFlags {
    /// Fixed chat-photo recipe and the one redraw. Always on (Graham, 2026-12-04).
    static let chatPhotoFix = "chatPhotoFix"
    /// Download and warm models a build points at. Off leaves downloads as they were.
    static let autoModelPrep = "autoModelPrep"

    static func on(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    static var chatPhotoFixOn: Bool { true }
    static var autoModelPrepOn: Bool { on(autoModelPrep) }
}

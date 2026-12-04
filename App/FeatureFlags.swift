import Foundation

/// In-app switches Graham can turn off without a new build. Each defaults on.
enum FeatureFlags {
    /// Fixed chat-photo recipe and the one redraw. Off uses the previous chat photos.
    static let chatPhotoFix = "chatPhotoFix"
    /// Download and warm models a build points at. Off leaves downloads as they were.
    static let autoModelPrep = "autoModelPrep"
    /// Show a finished chat photo while the judge checks it, with Keep and Let it go.
    /// Off, the picture stays hidden until the check is done, as before.
    static let seeCheckedPhoto = "seeCheckedPhoto"
    /// Studio > Erotic literature. Off hides the tool. Stories already on the phone stay there.
    static let eroticLiterature = "eroticLiterature"
    /// Studio > Captioned photos > From a zip. Off hides that. Photos already brought in stay.
    static let zipPhotoImport = "zipPhotoImport"
    /// Select on Captioned photos and on Her photos, to caption the ones he picks.
    /// Off hides Select. Photos already in Hope stay.
    static let galleryCaptionPick = "galleryCaptionPick"

    static func on(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    // These used to be switches in Settings. They're always on now (Graham, 2026-12-04), whatever
    // an old stored value says.
    static var chatPhotoFixOn: Bool { true }
    static var autoModelPrepOn: Bool { on(autoModelPrep) }
    static var seeCheckedPhotoOn: Bool { true }
    static var eroticLiteratureOn: Bool { true }
    static var zipPhotoImportOn: Bool { true }
    static var galleryCaptionPickOn: Bool { true }
}

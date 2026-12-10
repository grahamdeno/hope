import Foundation
import SwiftData
import HopeCore

/// A comic made in the Studio. Pages and cast are kept as JSON; pictures live in Application Support/Hope/Images.
@Model
final class Comic {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var title: String = ""
    var premise: String = ""
    var castData: Data = Data()
    var pagesData: Data = Data()
    /// The cover picture (title lettering is drawn over it in the reader).
    var coverFileName: String?
    /// The one story prompt it was made from, if any.
    var storyPrompt: String?
    /// The storyline developed from the prompt (through-line and one beat per page, see
    /// `Comics.Storyline.text`), so a resumed or rewritten page stays on its beat.
    var storyline: String?
    /// Made overnight, not from a tap in Studio.
    var isNightly: Bool = false
    /// Shown as New at the top of Comics until he opens it.
    var isNew: Bool = false
    /// He hearted this comic. Its premise can inform the next overnight one.
    var hearted: Bool = false
    /// A comic he brought in from a web gallery (Add from link): its page pictures in order, file names in
    /// Images. Empty for her own comics. Never used as an idea for her own comics.
    var importedData: Data = Data()

    init(title: String, premise: String) {
        self.title = title
        self.premise = premise
    }

    var others: [Comics.Character] {
        get { (try? JSONDecoder().decode([Comics.Character].self, from: castData)) ?? [] }
        set { castData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    var pages: [Comics.Page] {
        get { (try? JSONDecoder().decode([Comics.Page].self, from: pagesData)) ?? [] }
        set { pagesData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    var importedPages: [String] {
        get { (try? JSONDecoder().decode([String].self, from: importedData)) ?? [] }
        set { importedData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    var isImported: Bool { !importedData.isEmpty }

    var fileNames: [String] {
        [coverFileName].compactMap { $0 } + pages.flatMap { $0.panels.compactMap(\.fileName) } + importedPages
    }
}

/// A prose story written in the Studio. Kept in the on-device store, like a comic. Never exported.
@Model
final class LiteratureStory {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var title: String = ""
    /// What he asked for, typed on this phone.
    var request: String = ""
    var body: String = ""
    var wordCount: Int = 0
    /// For a book he brought in: its author, and where it came from ("pdf", "epub", "txt", "gutenberg", "pasted", "web").
    /// Empty for her own stories.
    var author: String = ""
    var source: String = ""
    /// The paragraph he last reached, so the reader opens where he left off.
    var readParagraph: Int = 0
    /// When he last opened it, for the shelf's "Pick up where you left off" card.
    var lastOpenedAt: Date?

    init(title: String, request: String, body: String) {
        self.title = title
        self.request = request
        self.body = body
        self.wordCount = EroticLiterature.wordCount(body)
    }
}

/// A captioned photo made in the Studio. Never part of the chat.
@Model
final class CaptionedPhoto {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    /// What he described.
    var request: String = ""
    var caption: String = ""
    var positionRaw: String = CaptionOverlay.Position.bottom.rawValue
    var seed: Int?
    /// The picture without text, so the caption can be changed without rendering again.
    var plainFileName: String?
    /// The picture with the caption drawn on. Both live in Application Support/Hope/Images.
    var fileName: String?
    /// "outline", "bar" or "soft" (CaptionOverlay.Style).
    var styleRaw: String = CaptionOverlay.Style.outline.rawValue
    /// On the photo, or in a band above or below it (CaptionLayout.Placement). Older photos: on it.
    var placementRaw: String = CaptionLayout.Placement.onPhoto.rawValue
    /// The band's color when the caption is off the photo (CaptionLayout.Band).
    var bandRaw: String = CaptionLayout.Band.auto.rawValue
    /// True for one of his own photos (from Photos or Files) rather than one made here.
    var imported: Bool = false
    /// What the vision model saw in an imported photo. Hidden; only used to write her caption.
    var seenDescription: String?
    /// An animated GIF (made here, pasted, or saved from a link); both files are GIFs.
    var isAnimated: Bool = false
    /// The link a GIF was saved from, kept as a note for him only.
    var sourceURL: String?
    /// For GIFs made here: seconds per frame and loop count (0 = forever).
    var frameDelay: Double = 0.4
    var loops: Int = 0
    /// Hearted in the library: feeds the same preferences as hearts in the chat.
    var hearted: Bool = false
    /// Neutral style/pose/framing/setting tags read on the phone, for images without a recipe.
    var styleTags: String?
    /// The full recipe when the picture was made by Hope (PhotoRecipe JSON).
    var recipeData: Data?

    init(request: String, caption: String, position: CaptionOverlay.Position) {
        self.request = request
        self.caption = caption
        self.positionRaw = position.rawValue
    }

    var position: CaptionOverlay.Position {
        get { CaptionOverlay.Position(rawValue: positionRaw) ?? .bottom }
        set { positionRaw = newValue.rawValue }
    }

    var placement: CaptionLayout.Placement {
        get { CaptionLayout.Placement(rawValue: placementRaw) ?? .onPhoto }
        set { placementRaw = newValue.rawValue }
    }
    var band: CaptionLayout.Band {
        get { CaptionLayout.Band(rawValue: bandRaw) ?? .auto }
        set { bandRaw = newValue.rawValue }
    }
    var style: CaptionOverlay.Style {
        get { CaptionOverlay.Style(rawValue: styleRaw) ?? .outline }
        set { styleRaw = newValue.rawValue }
    }
}

@Model
final class ChatMessage {
    var id: UUID = UUID()
    var roleRaw: String = ChatRole.user.rawValue
    var text: String = ""
    var createdAt: Date = Date()
    /// True for the setup interview, which is kept out of the main chat and the prompt.
    var isSetup: Bool = false
    /// A photo she sent: file name inside Application Support/Hope/Images.
    var imageFileName: String?
    /// The seed the photo was rendered with, for "Keep this look".
    var imageSeed: Int?
    /// The scene the photo shows; kept on the phone only, so the photo can be rendered again.
    var imageScene: String?
    /// Set when the photo could not be made.
    var imageNote: String?
    /// What he literally asked for when she sent this photo (framing, outfit, setting), kept for re-renders.
    var imageRequest: String?
    /// The room this photo is set in (its photo is the starting image), kept for re-renders.
    var imageRoomID: UUID?
    /// A photo Graham attached: file name inside Application Support/Hope/Images.
    var attachmentFileName: String?
    /// What the vision model saw in his photo. Hidden context for her reply; never shown.
    var attachmentDescription: String?
    /// Set when she could not look at his photo.
    var attachmentNote: String?
    /// He hearted it. Hearted replies become voice examples; hearted photos steer future photos.
    var hearted: Bool = false
    /// On-device sentence embedding of the text (Float32), for finding it again when it matters.
    var embeddingData: Data?
    /// Everything her photo was made with (PhotoRecipe JSON), so it can be made again or varied.
    var recipeData: Data?
    /// A reminder or calendar event she offered in this reply (`PhoneAction`), saved only after he taps Add.
    var phoneActionData: Data?
    /// She wrote this first, unprompted.
    var initiative: Bool = false
    /// Her photo is an animated GIF (made from one of the chat's photos).
    var imageIsAnimated: Bool = false
    /// What her photo showed (setting, outfit, hair, light, pose, seed, size, model), for the next
    /// photo to follow on from (`SceneState`, build 14).
    var sceneStateData: Data?
    /// The photo this one follows on from, and how ("edit" keeps more of it); nil for a fresh scene.
    var imageContinuesFrom: UUID?
    var imageContinuityRaw: String?
    /// An edit's starting photo: the first photo of its chain (never an edited output; t136u).
    var imageChainRoot: UUID?
    /// For a GIF being made: the chat message whose photo it animates.
    var gifSourceID: UUID?
    /// Something he shared to Hope (a link or the Share sheet) that she posts as her find:
    /// "image", "gif" or "video" (`FoundMedia.Kind`). Never part of her gallery, never shared out.
    var foundKindRaw: String?
    /// Its file inside Application Support/Hope/Images (complete file protection).
    var foundFileName: String?
    /// The link it came from, kept as a note for him only; never fetched again.
    var foundSourceURL: String?
    /// A video with sound.
    var foundHasAudio: Bool = false

    var foundKind: FoundMedia.Kind? { foundKindRaw.flatMap(FoundMedia.Kind.init(rawValue:)) }

    var sceneState: SceneState? {
        get { sceneStateData.flatMap { try? JSONDecoder().decode(SceneState.self, from: $0) } }
        set { sceneStateData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    var phoneAction: PhoneAction? {
        get { phoneActionData.flatMap { try? JSONDecoder().decode(PhoneAction.self, from: $0) } }
        set { phoneActionData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    init(role: ChatRole, text: String, isSetup: Bool = false, createdAt: Date = Date()) {
        self.roleRaw = role.rawValue
        self.text = text
        self.isSetup = isSetup
        self.createdAt = createdAt
    }

    var role: ChatRole { ChatRole(rawValue: roleRaw) ?? .user }
}

/// Something he sent to Hope that she keeps quietly: a link or file he shared, or a photo he sent her in
/// the chat (`fromHim`, a private copy). One row per picture, GIF or video, in the Found gallery
/// whether or not she has shown it to him yet. The file is inside
/// Application Support/Hope/Images. She shows them one at a time as her own message (`FoundLibrary`);
/// `shownCount` and `shownInCycle` drive the shuffle (`FoundShuffle` in HopeCore). Every property has
/// a default, so adding this model is a lightweight migration.
@Model
final class FoundItem {
    var id: UUID = UUID()
    /// `FoundMedia.Kind` raw value.
    var kindRaw: String = FoundMedia.Kind.image.rawValue
    /// Its file inside Application Support/Hope/Images (complete file protection).
    var fileName: String = ""
    /// The link it came from, kept as a note for him only; never fetched again.
    var sourceURL: String?
    /// A video with sound.
    var hasAudio: Bool = false
    var savedAt: Date = Date()
    /// How many times she has shown it in the chat.
    var shownCount: Int = 0
    /// The shuffle cycle she last showed it in; 0 when she never has.
    var shownInCycle: Int = 0
    var lastShownAt: Date?
    /// A photo he sent her in the chat (its file is a copy made for this row), not something from a link.
    var fromHim: Bool = false
    /// For `fromHim`: the chat message it was copied from, so deleting that message removes the copy.
    var originMessageID: UUID?
    /// A video he muted stays muted every time it plays (his request).
    var muted: Bool = false
    /// Hearted in the Found grid (filter: Hearted).
    var hearted: Bool = false
    /// Pulled on its own from a RedGIFs creator or tag he follows: that source's label ("@name" or
    /// "#tag"). Nil for everything he saved himself.
    var followLabel: String?
    /// A captioned copy made in the Found viewer: plays over and over in the viewer (his request), so
    /// the caption (and her reading of it) repeats like a GIF.
    var loops: Bool = false

    init(kind: FoundMedia.Kind, fileName: String, sourceURL: String?, hasAudio: Bool, savedAt: Date = Date()) {
        self.kindRaw = kind.rawValue
        self.fileName = fileName
        self.sourceURL = sourceURL
        self.hasAudio = hasAudio
        self.savedAt = savedAt
    }

    var kind: FoundMedia.Kind { FoundMedia.Kind(rawValue: kindRaw) ?? .image }
    var url: URL { Storage.imagesDirectory.appending(path: fileName) }
    var wasShown: Bool { shownCount > 0 }

    var record: FoundRecord {
        FoundRecord(id: id, savedAt: savedAt, shownCount: shownCount, shownInCycle: shownInCycle, lastShownAt: lastShownAt)
    }

    func apply(_ record: FoundRecord) {
        shownCount = record.shownCount
        shownInCycle = record.shownInCycle
        lastShownAt = record.lastShownAt
    }
}

@Model
final class RememberedFact {
    var id: UUID = UUID()
    var text: String = ""
    var createdAt: Date = Date()
    /// MemoryKind raw value.
    var kindRaw: String = MemoryKind.aboutHim.rawValue
    /// 1 (minor) to 5 (core).
    var importance: Int = 3
    /// Pinned memories are always in the prompt and never fade.
    var pinned: Bool = false
    /// Last time it was learned or confirmed (recency decay counts from here).
    var updatedAt: Date = Date()
    /// A follow-up (`MemoryKind.followUp`): she may ask about it from this time on (`DayReview.askAfter`).
    var askAfter: Date?
    /// When she was told to ask about it; it's raised once.
    var askedAt: Date?
    /// Set when her overnight review noted or updated it (the night's start), for "New last night".
    var reviewedAt: Date?

    init(text: String, kind: MemoryKind = .aboutHim, importance: Int = 3, pinned: Bool = false) {
        self.text = text
        self.kindRaw = kind.rawValue
        self.importance = importance
        self.pinned = pinned
    }

    var kind: MemoryKind {
        get { MemoryKind(rawValue: kindRaw) ?? .aboutHim }
        set { kindRaw = newValue.rawValue }
    }

    var item: MemoryItem {
        MemoryItem(id: id, text: text, kind: kind, importance: importance, pinned: pinned, updatedAt: updatedAt)
    }

    var followUp: DayReview.FollowUp? {
        guard kind == .followUp else { return nil }
        return DayReview.FollowUp(id: id, text: text, askAfter: askAfter ?? createdAt, askedAt: askedAt)
    }
}

/// A dated memory: an anniversary, a birthday, a plan or something he mentioned for a day. Found in
/// his messages on the phone; she brings it up on the day (or the day before) and when it's relevant.
@Model
final class DatedMemory {
    var id: UUID = UUID()
    var text: String = ""
    var date: Date = Date()
    var kindRaw: String = DatedKind.mention.rawValue
    var createdAt: Date = Date()
    var lastRaisedAt: Date?

    init(text: String, date: Date, kind: DatedKind) {
        self.text = text
        self.date = date
        self.kindRaw = kind.rawValue
    }

    var kind: DatedKind {
        get { DatedKind(rawValue: kindRaw) ?? .mention }
        set { kindRaw = newValue.rawValue }
    }

    var item: DatedItem { DatedItem(id: id, text: text, date: date, kind: kind, lastRaisedAt: lastRaisedAt) }
}

/// A message or photo she has ready to send first, at `deliverAt`. Made while the app is open;
/// shown in the chat (timestamped at delivery) once that time comes. The notification says only "Hope".
@Model
final class PendingMessage {
    var id: UUID = UUID()
    var deliverAt: Date = Date()
    var createdAt: Date = Date()
    /// "text" or "photo".
    var kindRaw: String = "text"
    var text: String = ""
    var imageFileName: String?
    var imageScene: String?
    var imageRequest: String?
    var imageSeed: Int?
    var recipeData: Data?
    /// How many chat messages there were when it was written; newer chat makes it stale.
    var chatCount: Int = 0
    var ready: Bool = false

    init(deliverAt: Date, kind: String, chatCount: Int) {
        self.deliverAt = deliverAt
        self.kindRaw = kind
        self.chatCount = chatCount
    }
}

/// The recipe of a photo he deleted or had redone: a soft "less of this" for future photos.
@Model
final class RejectedPhoto {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var prompt: String = ""

    init(prompt: String) { self.prompt = prompt }
}

/// A room in his house: a name and up to `Rooms.maxPhotos` photos of it (file names inside
/// Application Support/Hope/Images, complete file protection, never in Photos or the repo).
@Model
final class Room {
    var id: UUID = UUID()
    var name: String = ""
    var order: Int = 0
    var createdAt: Date = Date()
    var photosData: Data?
    /// The mood he gave this room, in his words. Read by her in the chat while the room is picked.
    var mood: String = ""

    init(name: String, order: Int) {
        self.name = name
        self.order = order
    }

    var photos: [String] {
        get { photosData.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? [] }
        set { photosData = try? JSONEncoder().encode(newValue) }
    }
}

/// One row: the running summary, the persona profile and memory bookkeeping.
@Model
final class Relationship {
    var summary: String = ""
    var summaryUpdatedAt: Date?
    var summaryUpdatedAtTurn: Int = 0
    var completedTurns: Int = 0
    var profileData: Data = Data()
    var setupAnswered: Int = 0
    var setupComplete: Bool = false
    /// The seed reused for every photo, so she keeps the same look.
    var lookSeed: Int?
    /// "Her look from a photo": the reference image (inside Application Support/Hope/Images), used as the
    /// starting image for every photo she sends.
    var lookReferenceFileName: String?
    /// "Her look from a photo", several: JSON list of LookRef (file name + framing tag).
    var lookRefsData: Data?
    /// The Face ID-locked intimate reference set (file names and neutral tags only).
    var privateRefsData: Data?
    /// The "How close to her look" slider, 0 (looser) to 1 (closer).
    var lookCloseness: Double = 0.5
    /// True once the reference has been offered after her first photo (or one was set).
    var lookReferenceOffered: Bool = false
    /// Her core identity sheet, written by him. Read on every turn, never summarized away.
    var coreSheet: String = ""
    /// Lines he wrote showing how she texts, one per line.
    var voiceExamplesText: String = ""
    /// Her mood (MoodState JSON), carried across days.
    var moodData: Data?

    var mood: MoodState {
        get { moodData.flatMap { try? JSONDecoder().decode(MoodState.self, from: $0) } ?? MoodState(updatedAt: Date()) }
        set { moodData = try? JSONEncoder().encode(newValue) }
    }

    var voiceExamples: [String] {
        voiceExamplesText.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    init() {}

    /// Her reference photos. A single reference from an earlier build shows up here as a close-up.
    var privateRefs: [PrivateRef] {
        get { privateRefsData.flatMap { try? JSONDecoder().decode([PrivateRef].self, from: $0) } ?? [] }
        set { privateRefsData = try? JSONEncoder().encode(newValue) }
    }

    var lookRefs: [LookRef] {
        get {
            if let lookRefsData, let refs = try? JSONDecoder().decode([LookRef].self, from: lookRefsData) {
                return refs
            }
            if let legacy = lookReferenceFileName { return [LookRef(fileName: legacy, framing: .closeUp)] }
            return []
        }
        set {
            lookRefsData = try? JSONEncoder().encode(newValue)
            lookReferenceFileName = nil
        }
    }

    var profile: PersonaProfile {
        get { (try? JSONDecoder().decode(PersonaProfile.self, from: profileData)) ?? PersonaProfile() }
        set { profileData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    static func current(in context: ModelContext) -> Relationship {
        if let existing = try? context.fetch(FetchDescriptor<Relationship>()).first {
            return existing
        }
        let fresh = Relationship()
        context.insert(fresh)
        try? context.save()
        return fresh
    }
}

enum Storage {
    /// Application Support/Hope/Images. Photos stay inside the app; they never go to Photos.
    static var imagesDirectory: URL {
        let url = directory.appending(path: "Images", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        protect(url)
        return url
    }

    /// Application Support/Hope, kept out of backups. The folder itself has the after-first-unlock class
    /// (2026-12-09) so the store's journal files can be made while the phone is locked (night jobs);
    /// Images, Intruders and Her album keep complete protection.
    static var directory: URL {
        let base = URL.applicationSupportDirectory.appending(path: "Hope", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(
            at: base,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        protectStore(base)
        return base
    }

    /// Writes a new picture with complete protection. While the phone is locked (a picture that
    /// finished in the background) a file can't be made that way, so it is written so that it can be
    /// created now and given complete protection as soon as he's back (`finishLockedWrites`).
    static func writePicture(_ data: Data, to url: URL) throws {
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            protect(url)
        } catch {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = url
            try? target.setResourceValues(values)
            var waiting = UserDefaults.standard.stringArray(forKey: lockedWritesKey) ?? []
            waiting.append(url.lastPathComponent)
            UserDefaults.standard.set(waiting, forKey: lockedWritesKey)
        }
    }

    private static let lockedWritesKey = "lockedPictureWrites"

    /// Gives complete protection to pictures written while the phone was locked.
    static func finishLockedWrites() {
        guard let waiting = UserDefaults.standard.stringArray(forKey: lockedWritesKey), !waiting.isEmpty else { return }
        for name in waiting { protect(imagesDirectory.appending(path: name)) }
        UserDefaults.standard.removeObject(forKey: lockedWritesKey)
    }

    static func protect(_ url: URL) {
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }

    /// Downloaded model weights only (never his data): readable after the first unlock, so the chat,
    /// vision and image models, which are read from disk while they run, don't fail when the phone
    /// locks mid-reply. The store, persona, chat and every image keep complete protection.
    static func protectModel(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }

    /// Moves model files saved by earlier builds (complete protection) to the model class. Runs while
    /// the app is open, so the phone is unlocked.
    static func relaxModelProtection(under root: URL) {
        protectModel(root)
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let item as URL in items { protectModel(item) }
    }

    /// The Neural Engine's prepared copies of the photo, upscaler and voice models (Core ML writes
    /// them under Library/Caches). The app's default file protection is complete, so with the phone
    /// locked those copies can't be read and a photo that was drawing stops. They are model weights,
    /// never his data, so they get the model class: readable after the first unlock. Their parent
    /// cache folders named for the Neural Engine get it too, so copies made later start that way.
    /// Runs while Hope is open (the phone is unlocked). His chat place and every other cache keep
    /// complete protection.
    static func relaxPreparedModelCaches() {
        let caches = URL.cachesDirectory.standardizedFileURL
        let fm = FileManager.default
        var folders: Set<URL> = []
        for relative in CacheHygiene.snapshot(caches: caches).keys {
            let root = caches.appending(path: relative).standardizedFileURL
            protectModel(root)
            if let items = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
                for case let item as URL in items { protectModel(item) }
            }
            var parent = root.deletingLastPathComponent().standardizedFileURL
            while parent.path.count > caches.path.count, parent.path.hasPrefix(caches.path) {
                let name = parent.lastPathComponent.lowercased()
                if name.contains("e5rt") || name.contains("e5bundle") || name.contains("espresso") { folders.insert(parent) }
                parent = parent.deletingLastPathComponent().standardizedFileURL
            }
        }
        for folder in folders { protectModel(folder) }
    }

    static func makeContainer() -> ModelContainer {
        let schema = Schema([ChatMessage.self, RememberedFact.self, Relationship.self, CaptionedPhoto.self, Comic.self, Room.self,
                             PendingMessage.self, RejectedPhoto.self, DatedMemory.self, FoundItem.self, LiteratureStory.self])
        let storeURL = directory.appending(path: "Hope.store")
        let config = ModelConfiguration(schema: schema, url: storeURL, allowsSave: true, cloudKitDatabase: .none)
        // Protection first, so the journal files SQLite makes now start with the right class.
        protectStoreFiles()
        do {
            let container = try ModelContainer(for: schema, configurations: [config])
            protectStoreFiles()
            return container
        } catch {
            fatalError("Could not open the on-device store: \(error)")
        }
    }

    /// The store and its -wal/-shm companions: readable after the first unlock (iOS's own default
    /// class), so a night job that starts Hope with the phone locked can open them. With complete
    /// protection that start couldn't open the store and Hope stopped (the overnight crash, 2026-12-09).
    /// Still encrypted while the phone is off or restarted and not yet unlocked.
    static func protectStoreFiles() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for item in items where item.lastPathComponent.hasPrefix("Hope.store") {
            protectStore(item)
        }
    }

    /// After-first-unlock class, kept out of backups (the store, its folder, the launch probe).
    static func protectStore(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }
}

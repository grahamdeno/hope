#if DEBUG
import SwiftUI
import SwiftData
import UIKit
import HopeCore

/// Debug builds only (the manual Simulator walkthrough, `.github/workflows/sim-walkthrough.yml`). Nothing here is in
/// TestFlight builds.
///
/// `-HopeWalkthrough <screen>` opens one screen on a throwaway in-memory store filled with placeholder data
/// (tokens like NAME_A and FACT_A, drawn colour pictures; no persona text), so `scripts/sim_walkthrough.sh` can
/// screenshot it. `-HopeWalkthrough app` runs the real app (RootView, the Simulator's own store) for the
/// scenarios: first launch, setup, leaving and coming back, kill and reopen.
/// `-HopeWalkthroughModels ready` makes the model store report both models as on the phone (none is ever
/// loaded or downloaded in a walkthrough); `missing` leaves the first-run download screen.
/// `-HopeWalkthroughSeed 1` fills an empty store with the placeholder data (app mode only).
enum Walkthrough {
    enum Screen: String, CaseIterable {
        case app
        // Chat
        case chatHome, herSheet, chatGallery
        // First run
        case download, setup, lock
        // Library and things she makes
        case bookshelf, compose, storyWriting, comics, newComic, found, following, captions, gifMaker, addFromLink, sendLater
        // Her details pages
        case whoSheIs, profile, memoryPage, memory, storage, backup, lovedReplies, rooms
        // Settings areas and their Advanced pages
        case herCamera, herCameraAdvanced, herMind, herMindAdvanced, deeperThinking, herVoice, herVoiceAdvanced,
             writesFirst, writesFirstAdvanced, whatSheMakes, nightlyComic, whatSheNotices, whatSheNoticesAdvanced,
             betweenUs, betweenUsAdvanced, decoy, intruders
        // Work in progress and night jobs
        case jobs, nightMode
    }

    static var screen: Screen? { argument("-HopeWalkthrough").flatMap(Screen.init(rawValue:)) }
    static var active: Bool { screen != nil }
    static var modelsReady: Bool { (argument("-HopeWalkthroughModels") ?? "ready") == "ready" }
    static var seeds: Bool { argument("-HopeWalkthroughSeed") == "1" }

    private static func argument(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    /// The walkthrough's report (tmp/hope-walkthrough.txt), read by sim_walkthrough.sh.
    static func note(_ line: String) {
        let url = FileManager.default.temporaryDirectory.appending(path: "hope-walkthrough.txt")
        let text = line + "\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(Data(text.utf8)); try? handle.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    // MARK: Store

    static func makeContainer(for screen: Screen) -> ModelContainer {
        // The Z start gate (PR 211) would show the decoy on every launch; the walkthrough is past it.
        UserDefaults.standard.set(true, forKey: "startGateDone")
        if screen == .app {
            let store = Storage.makeContainer()
            let context = ModelContext(store)
            let empty = ((try? context.fetchCount(FetchDescriptor<ChatMessage>())) ?? 0) == 0
            if seeds, empty { seed(context, setupDone: true) }
            note("app mode: models \(modelsReady ? "ready" : "missing"), seeded \(seeds && empty)")
            return store
        }
        let schema = Schema([ChatMessage.self, RememberedFact.self, Relationship.self, CaptionedPhoto.self, Comic.self, Room.self,
                             PendingMessage.self, RejectedPhoto.self, DatedMemory.self, FoundItem.self, LiteratureStory.self])
        let container = try! ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        seed(ModelContext(container), setupDone: screen != .setup)
        note("opened \(screen.rawValue)")
        return container
    }

    /// Placeholder data only: tokens and plain drawn pictures, never persona or explicit text.
    static func seed(_ context: ModelContext, setupDone: Bool) {
        let relationship = Relationship()
        var profile = relationship.profile
        profile.herName = "NAME_A"
        relationship.profile = profile
        relationship.setupComplete = setupDone
        relationship.summary = "SUMMARY_A"
        context.insert(relationship)

        let start = Date(timeIntervalSinceNow: -2 * 86_400)
        for index in 0..<24 {
            let role: ChatRole = index % 2 == 0 ? .user : .assistant
            let message = ChatMessage(role: role, text: "Placeholder message \(index + 1).",
                                      createdAt: start.addingTimeInterval(Double(index) * 1_800))
            if role == .assistant, index % 6 == 1, let name = picture(index) {
                message.imageScene = "placeholder"
                message.imageFileName = name
            }
            context.insert(message)
        }
        for index in 0..<12 {
            guard let name = picture(100 + index) else { continue }
            let photo = CaptionedPhoto(request: "placeholder \(index)", caption: index % 3 == 0 ? "CAPTION_\(index)" : "", position: .bottom)
            photo.plainFileName = name
            if index % 3 == 0 { photo.fileName = name }
            photo.hearted = index % 4 == 0
            context.insert(photo)
        }
        for index in 0..<9 {
            guard let name = picture(200 + index) else { continue }
            context.insert(FoundItem(kind: .image, fileName: name, sourceURL: nil, hasAudio: false,
                                     savedAt: Date(timeIntervalSinceNow: Double(-index) * 3_600)))
        }
        for index in 0..<5 {
            let body = (1...40).map { "Placeholder sentence \($0) of book \(index + 1)." }.joined(separator: " ")
            context.insert(LiteratureStory(title: "BOOK_\(index + 1)", request: "", body: body))
        }
        for index in 0..<3 {
            context.insert(Comic(title: "COMIC_\(index + 1)", premise: "PREMISE_\(index + 1)"))
        }
        for index in 0..<6 {
            context.insert(RememberedFact(text: "FACT_\(index + 1)", pinned: index == 0))
        }
        try? context.save()
    }

    /// A plain drawn picture (colour field and a circle) in Images; returns its file name.
    private static func picture(_ index: Int) -> String? {
        let side = 768
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).jpegData(withCompressionQuality: 0.8) { ctx in
            UIColor(hue: CGFloat(index % 12) / 12, saturation: 0.55, brightness: 0.75, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            UIColor.white.withAlphaComponent(0.85).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: side / 4, y: side / 4, width: side / 2, height: side / 2))
        }
        let name = "walkthrough-\(index).jpg"
        guard (try? data.write(to: Storage.imagesDirectory.appending(path: name))) != nil else { return nil }
        return name
    }

    // MARK: Screens

    struct HarnessView: View {
        let screen: Screen
        @State private var chat = ChatController()
        @State private var navigation = AppNavigation()

        var body: some View {
            content
                .environment(chat)
                .environment(navigation)
                .onAppear { Walkthrough.note("on screen \(screen.rawValue)") }
        }

        @ViewBuilder
        private var content: some View {
            switch screen {
            case .app: RootView()
            case .chatHome: ChatHome()
            case .herSheet: ChatHome().onAppear { navigation.showingDetails = true }
            case .download: DownloadView()
            case .setup: SetupView()
            case .lock: LockView(unlock: {})
            default: NavigationStack { page }
            }
        }

        @ViewBuilder
        private var page: some View {
            switch screen {
            case .chatGallery: ChatGalleryView { _ in }
            case .bookshelf: LiteratureLibraryView()
            case .compose: LiteratureComposeView { _ in }
            case .storyWriting: StoryWritingScreen {}
            case .comics: ComicsListView()
            case .newComic: NewComicSheet { _ in }
            case .found: FoundGalleryView(herName: "NAME_A", onShared: {})
            case .following: FollowingView()
            case .captions: CaptionedPhotosView()
            case .gifMaker: GIFMakerView { _ in }
            case .addFromLink: AddFromLinkView {}
            case .sendLater: SendLaterSheet(herName: "NAME_A") { _ in }
            case .whoSheIs: WhoSheIsPage()
            case .profile: HerProfileView()
            case .memoryPage: HerMemoryPage()
            case .memory: MemoryView()
            case .storage: StorageView()
            case .backup: BackupView()
            case .lovedReplies: LovedRepliesView()
            case .rooms: RoomsView()
            case .herCamera: PhotoSettingsView()
            case .herCameraAdvanced: PhotoAdvancedSettingsView()
            case .herMind: ModelSettingsView()
            case .herMindAdvanced: AdvancedModelSettingsView()
            case .deeperThinking: ThinkingCloudSettingsView()
            case .herVoice: HerVoiceSettingsView()
            case .herVoiceAdvanced: HerVoiceAdvancedView()
            case .writesFirst: InitiativeSettingsView()
            case .writesFirstAdvanced: InitiativeAdvancedView()
            case .whatSheMakes: StudioSettingsView()
            case .nightlyComic: NightlyComicSettingsView()
            case .whatSheNotices: WhatSheNoticesPage()
            case .whatSheNoticesAdvanced: WorldContextSettingsView()
            case .betweenUs: PhonePrivacySettingsView()
            case .betweenUsAdvanced: PrivacyAdvancedView()
            case .decoy: DecoySettingsView()
            case .intruders: IntruderLogView()
            case .jobs: JobsView()
            case .nightMode: NightModeView()
            case .app, .chatHome, .herSheet, .download, .setup, .lock: EmptyView()
            }
        }
    }
}
#endif

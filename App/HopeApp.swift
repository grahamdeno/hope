import SwiftUI
import SwiftData
import UIKit

@main
struct HopeApp: App {
    let container: ModelContainer
    @State private var modelStore = ModelStore()
    @State private var settings = AppSettings()

    init() {
        #if DEBUG
        if let screen = UITestHarness.screen {
            container = UITestHarness.makeContainer(for: screen)
            return
        }
        #endif
        HopeBackup.applyPendingRestore()
        container = Storage.makeContainer()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let screen = UITestHarness.screen {
                    UITestHarness.HarnessView(screen: screen)
                } else {
                    RootView()
                }
                #else
                RootView()
                #endif
            }
            .environment(modelStore)
            .environment(settings)
            .preferredColorScheme(.dark)
        }
        .modelContainer(container)
    }
}

#if DEBUG
/// Debug builds only (CI's Simulator UI test): `-HopeUITest gifMaker` (or `captions`) opens that
/// Studio screen straight away on a throwaway in-memory store filled with `-HopeUITestPhotos` drawn
/// pictures of `-HopeUITestSide` pixels, so the test can check that the screen opens without
/// crashing and how much memory it takes. Nothing here is in TestFlight builds.
enum UITestHarness {
    enum Screen: String { case gifMaker, captions, studioGIF, chatGIF, chatGallery, galleryPager }

    /// The gallery test opens the full-screen pager and swipes through it.
    static var opensPager: Bool { screen == .galleryPager }

    static var screen: Screen? {
        argument("-HopeUITest").flatMap(Screen.init(rawValue:))
    }

    /// The test's report (tmp/hope-uitest.txt), one timestamped line per note, read by ui_smoke.sh.
    static let launched = Date()
    static func note(_ line: String) {
        let url = FileManager.default.temporaryDirectory.appending(path: "hope-uitest.txt")
        let text = String(format: "%5.1f s  ", Date().timeIntervalSince(launched)) + line + "\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(Data(text.utf8)); try? handle.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    private static func argument(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    static func makeContainer(for screen: Screen) -> ModelContainer {
        let schema = Schema([ChatMessage.self, RememberedFact.self, Relationship.self, CaptionedPhoto.self, Comic.self, Room.self,
                             PendingMessage.self, RejectedPhoto.self, DatedMemory.self])
        let container = try! ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let count = Int(argument("-HopeUITestPhotos") ?? "") ?? 24
        let side = Int(argument("-HopeUITestSide") ?? "") ?? 1024
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appending(path: "hope-uitest.txt"))
        note("launched \(screen.rawValue)")
        let context = ModelContext(container)
        for index in 0..<count {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: {
                let format = UIGraphicsImageRendererFormat(); format.scale = 1; return format
            }())
            let data = renderer.jpegData(withCompressionQuality: 0.8) { ctx in
                UIColor(hue: CGFloat(index % 12) / 12, saturation: 0.6, brightness: 0.8, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
                UIColor.white.setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: side / 4, y: side / 4, width: side / 2, height: side / 2))
            }
            let name = "uitest-\(index).jpg"
            try? data.write(to: Storage.imagesDirectory.appending(path: name))
            let photo = CaptionedPhoto(request: index % 2 == 0 ? "test frame \(index)" : "", caption: "", position: .bottom)
            photo.plainFileName = name
            photo.seed = index % 2 == 0 ? 1000 + index : nil
            photo.imported = index % 2 == 1
            photo.hearted = index % 5 == 0
            if index % 3 == 0 { photo.fileName = name; photo.caption = "caption \(index)" }
            context.insert(photo)
            if screen == .chatGallery || screen == .galleryPager {
                // Her photos in the chat, one per message, oldest first.
                let message = ChatMessage(role: .assistant, text: "", createdAt: Date(timeIntervalSinceNow: Double(index - count) * 60))
                message.imageScene = "test"
                message.imageFileName = name
                context.insert(message)
            }
        }
        // A few animated GIFs too, as in a real library.
        for index in 0..<3 {
            let frames = (0..<4).compactMap { frame -> CGImage? in
                UIGraphicsImageRenderer(size: CGSize(width: 320, height: 320)).image { ctx in
                    UIColor(hue: CGFloat(frame) / 4, saturation: 0.7, brightness: 0.9, alpha: 1).setFill()
                    ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
                }.cgImage
            }
            if let data = GIFTools.encode(GIFTools.Frames(images: frames, delays: [0.2, 0.2, 0.2, 0.2], loops: 0)),
               let name = try? GIFTools.write(data) {
                let gif = CaptionedPhoto(request: "", caption: "", position: .bottom)
                gif.isAnimated = true
                gif.imported = true
                gif.plainFileName = name
                gif.fileName = index == 0 ? name : nil
                context.insert(gif)
                if index == 0, screen == .chatGIF, let chatName = try? GIFTools.write(data) {
                    let message = ChatMessage(role: .assistant, text: "Here it is, moving.")
                    message.imageScene = "test"
                    message.imageFileName = chatName
                    message.imageIsAnimated = true
                    context.insert(message)
                }
            }
        }
        try? context.save()
        note("library ready: \(count) pictures of \(side) px and 3 GIFs")
        return container
    }

    struct HarnessView: View {
        let screen: Screen
        @State private var chat = ChatController()

        var body: some View {
            NavigationStack {
                switch screen {
                case .gifMaker: GIFMakerView { _ in }
                case .captions, .studioGIF: CaptionedPhotosView()
                case .chatGIF: ChatGIFHarness()
                case .chatGallery, .galleryPager: ChatGalleryView { id in UITestHarness.note("jump to \(id)") }
                }
            }
            .environment(chat)
            .onAppear { UITestHarness.note("opened \(screen.rawValue)") }
            .task {
                // A heartbeat from the main thread: if these stop, the main thread is stuck.
                for _ in 0..<8 {
                    try? await Task.sleep(for: .seconds(3))
                    UITestHarness.note("main thread alive; \(StudioThumbCache.debugRequested) cells loaded a picture; "
                        + "full-size decode would be \(StudioThumbCache.debugFullBytes >> 20) MB, thumbnails take \(StudioThumbCache.debugThumbBytes >> 20) MB")
                }
            }
        }
    }

    /// Her GIF reply as the chat shows it.
    struct ChatGIFHarness: View {
        @Query private var messages: [ChatMessage]
        var body: some View {
            ScrollView {
                ForEach(messages) { message in
                    PhotoBubble(message: message, progress: nil)
                }
            }
        }
    }
}
#endif

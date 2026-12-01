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
    enum Screen: String { case gifMaker, captions, studioGIF, chatGIF }

    static var screen: Screen? {
        argument("-HopeUITest").flatMap(Screen.init(rawValue:))
    }

    private static func argument(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    static func makeContainer(for screen: Screen) -> ModelContainer {
        let schema = Schema([ChatMessage.self, RememberedFact.self, Relationship.self, CaptionedPhoto.self, Comic.self, Room.self,
                             PendingMessage.self, RejectedPhoto.self])
        let container = try! ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let count = Int(argument("-HopeUITestPhotos") ?? "") ?? 24
        let side = Int(argument("-HopeUITestSide") ?? "") ?? 1024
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
                }
            }
            .environment(chat)
            .onAppear { print("HOPE_UITEST_OPENED \(screen.rawValue)") }
            .task {
                try? await Task.sleep(for: .seconds(15))
                let report = "HOPE_UITEST_THUMBS \(screen.rawValue): \(StudioThumbCache.debugRequested) cells loaded a picture; "
                    + "full-size decode would be \(StudioThumbCache.debugFullBytes >> 20) MB, thumbnails take \(StudioThumbCache.debugThumbBytes >> 20) MB"
                try? report.write(to: FileManager.default.temporaryDirectory.appending(path: "hope-uitest.txt"), atomically: true, encoding: .utf8)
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

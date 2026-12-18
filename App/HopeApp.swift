import SwiftUI
import HopeCore
import AVFoundation
import SwiftData
import UIKit

@main
struct HopeApp: App {
    @UIApplicationDelegateAdaptor(HopeAppDelegate.self) private var appDelegate
    /// Nil only on a locked start (`LaunchGuard`): nothing is opened or read then.
    let container: ModelContainer?
    @State private var modelStore: ModelStore?
    @State private var settings: AppSettings?

    init() {
        if LaunchGuard.isLockedLaunch {
            LaunchGuard.waitForUnlock()
            container = nil
            _modelStore = State(initialValue: nil)
            _settings = State(initialValue: nil)
            return
        }
        LaunchGuard.markNormalLaunch()
        _modelStore = State(initialValue: ModelStore())
        _settings = State(initialValue: AppSettings())
        NeverMentionSection.apply()
        NightlyComicScheduler.register()
        QueuedJobsBackgroundTask.register()
        AudioPrep.register()
        MorningPrep.register()
        FollowingSync.register()
        DayReviewScheduler.register()
        BackgroundRender.watchAppState()
        #if DEBUG
        if let screen = Walkthrough.screen {
            container = Walkthrough.makeContainer(for: screen)
            return
        }
        if let screen = UITestHarness.screen {
            container = UITestHarness.makeContainer(for: screen)
            return
        }
        #endif
        HopeBackup.applyPendingRestore()
        let store = Storage.makeContainer()
        container = store
        FollowingSync.shared.attach(container: store)
        AudioPrep.shared.attach(container: store)
    }

    var body: some Scene {
        WindowGroup {
            if let container, let modelStore, let settings {
                Group {
                    #if DEBUG
                    if let screen = Walkthrough.screen {
                        Walkthrough.HarnessView(screen: screen)
                    } else if let screen = UITestHarness.screen {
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
                .modelContainer(container)
            } else {
                // A locked start (night job); Hope quits at unlock, so this is never seen in use.
                Color.black.ignoresSafeArea()
            }
        }
    }
}

#if DEBUG
/// Debug builds only (CI's Simulator UI test): `-HopeUITest gifMaker` (or `captions`) opens that
/// Studio screen straight away on a throwaway in-memory store filled with `-HopeUITestPhotos` drawn
/// pictures of `-HopeUITestSide` pixels, so the test can check that the screen opens without
/// crashing and how much memory it takes. Nothing here is in TestFlight builds.
enum UITestHarness {
    enum Screen: String { case gifMaker, captions, studioGIF, chatGIF, chatGallery, galleryPager, redditGIF, backgroundRender, bigHash, rangedFetch, motionGIF }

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
                             PendingMessage.self, RejectedPhoto.self, DatedMemory.self, FoundItem.self, LiteratureStory.self])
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
                case .redditGIF: RedditGIFHarness()
                case .backgroundRender: BackgroundRenderHarness()
                case .bigHash: BigHashHarness()
                case .rangedFetch: RangedFetchHarness()
                case .motionGIF: MotionGIFHarness()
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

    /// The Reddit link screen, and a long, large synthetic clip (no network) made into a GIF with the
    /// app's own VideoGIF limits, to show it stays within memory.
    struct RedditGIFHarness: View {
        var body: some View {
            GIFFromLinkView { _ in }
                .task {
                    do {
                        let file = try await UITestHarness.syntheticVideo(seconds: 12, width: 1280, height: 720)
                        let started = Date()
                        let gif = try await Task.detached { try await VideoGIF.make(from: file) }.value
                        let frames = GIFTools.frameCount(gif)
                        let size = GIFTools.frames(gif).map { "\($0.images.first?.width ?? 0) x \($0.images.first?.height ?? 0)" } ?? "?"
                        UITestHarness.note(String(format: "VIDEO GIF OK: %d frames, %@, %d KB, %.1f s", frames, size, gif.count / 1024, Date().timeIntervalSince(started)))
                        try? FileManager.default.removeItem(at: file)
                    } catch {
                        UITestHarness.note("VIDEO GIF FAILED: \(error.localizedDescription)")
                    }
                }
        }
    }

    /// GIF motion (build 19): Warp and In-between through the app's own GIFMotionRender on a synthetic
    /// moving pattern (no people, no model), written as GIFs the way the GIF maker does, and the
    /// AI video model's state.
    struct MotionGIFHarness: View {
        var body: some View {
            GIFMakerView { _ in }
                .task {
                    func pattern(_ cx: Double) -> CGImage? {
                        GIFMotionRender.cgImage(RGBAImage(width: 384, height: 512) { x, y in
                            if hypot(Double(x) - cx, Double(y) - 256) < 80 { return (235, 190, 60) }
                            let v = 70 + 30 * sin(Double(x) * 0.21) * cos(Double(y) * 0.17)
                            return (UInt8(v), UInt8(v + 15), UInt8(v + 40))
                        })
                    }
                    do {
                        guard let a = pattern(120), let b = pattern(170) else { throw GIFMotionRender.Unreadable() }
                        var started = Date()
                        let warp = try await GIFMotionRender.warp(a, preset: .drip, strength: 0.6, mask: nil) { _ in }
                        let warpGIF = GIFTools.encode(GIFTools.Frames(images: warp, delays: Array(repeating: MotionWarp.frameDelay, count: warp.count), loops: 0))
                        UITestHarness.note(String(format: "MOTION WARP OK: %d frames, %d KB, %.1f s", warp.count, (warpGIF?.count ?? 0) / 1024, Date().timeIntervalSince(started)))
                        started = Date()
                        let filled = try await GIFMotionRender.inBetween([a, b], loop: true) { _ in }
                        let ibGIF = GIFTools.encode(GIFTools.Frames(images: filled.frames, delays: Array(repeating: 0.04, count: filled.frames.count), loops: 0))
                        UITestHarness.note(String(format: "MOTION INBETWEEN OK: %d frames, %d of 2 pairs with Vision flow, %d KB, %.1f s",
                                                  filled.frames.count, filled.flowPairs, (ibGIF?.count ?? 0) / 1024, Date().timeIntervalSince(started)))
                        UITestHarness.note("MOTION VIDEO STATE: \(VideoMotionModel.shared.shortStatus)")
                    } catch {
                        UITestHarness.note("MOTION FAILED: \(error.localizedDescription)")
                    }
                }
        }
    }

    /// The background picture path without the image model: the Info.plist entry, the saved queue
    /// across an expiry, and a 12 s stand-in job that the UI test sends to the background part way.
    struct BackgroundRenderHarness: View {
        @Environment(\.scenePhase) private var scenePhase

        var body: some View {
            Text("Background picture test")
                .onChange(of: scenePhase) {
                    let remaining = UIApplication.shared.backgroundTimeRemaining
                    UITestHarness.note("BG PHASE \(scenePhase == .background ? "background" : scenePhase == .active ? "active" : "inactive")"
                        + (scenePhase == .background ? String(format: ", background time left %.0f s", remaining > 1e6 ? -1 : remaining) : ""))
                }
                .task { await run() }
        }

        private func state() -> String {
            switch UIApplication.shared.applicationState {
            case .background: "background"
            case .active: "active"
            default: "inactive"
            }
        }

        @MainActor private func run() async {
            var problems: [String] = []
            let ids = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
            if !ids.contains(BackgroundPolicy.identifierPrefix + "*") { problems.append("Info.plist has no task identifier") }
            BackgroundRender.queue = PendingRenders()
            // An expiry: the stop hook runs once and the job stays queued with how far it got.
            let expiring = UUID()
            var stops = 0
            BackgroundRender.shared.begin(job: expiring, isGIF: false, seed: 42) { stops += 1 }
            BackgroundRender.shared.progress(job: expiring, fraction: 0.5)
            BackgroundRender.shared.debugExpire(expiring)
            BackgroundRender.shared.debugExpire(expiring)
            BackgroundRender.shared.end(job: expiring, produced: false, keepQueued: true)
            let kept = BackgroundRender.queue.jobs.first { $0.messageID == expiring }
            if stops != 1 { problems.append("stop hook ran \(stops) times") }
            if kept?.fraction != 0.5 || kept?.seed != 42 || kept?.checkpointedAt == nil { problems.append("expired job not kept with its checkpoint") }
            // A finished job leaves the queue.
            let done = UUID()
            BackgroundRender.shared.begin(job: done, isGIF: true, seed: nil) {}
            BackgroundRender.shared.end(job: done, produced: false)
            if BackgroundRender.queue.jobs.contains(where: { $0.messageID == done }) { problems.append("finished job still queued") }
            BackgroundRender.queue = PendingRenders()
            UITestHarness.note(problems.isEmpty ? "BG CHECKS OK" : "BG CHECKS FAILED: \(problems.joined(separator: "; "))")

            // The stand-in job: 12 s of steps; the test leaves the app 4 s in.
            let job = UUID()
            var stopped = false
            BackgroundRender.shared.begin(job: job, isGIF: false, seed: 1) { stopped = true }
            UITestHarness.note("BG PLAN \(BackgroundRender.shared.lastPlan)")
            for step in 1...24 {
                try? await Task.sleep(for: .milliseconds(500))
                if stopped { break }
                BackgroundRender.shared.progress(job: job, fraction: Double(step) / 24)
                if step % 4 == 0 || state() == "background" { UITestHarness.note("BG STEP \(step)/24 app \(state())") }
            }
            if stopped {
                BackgroundRender.shared.end(job: job, produced: false, keepQueued: true)
                UITestHarness.note("BG JOB STOPPED (time ran out), queued: \(BackgroundRender.queue.jobs.count)")
            } else {
                let where_ = state()
                BackgroundRender.shared.end(job: job, produced: true)
                UITestHarness.note("BG JOB DONE app \(where_), queued: \(BackgroundRender.queue.jobs.count)")
            }
        }
    }

    /// Build 14's model-download crash: checking a multi-GB download kept every 8 MB chunk in memory.
    /// Hashes a 3 GB file (sparse, so it takes no real disk) the way a model download is checked and
    /// records the most memory the app used while doing it.
    struct BigHashHarness: View {
        var body: some View {
            Text("Big file check test")
                .task {
                    let url = FileManager.default.temporaryDirectory.appending(path: "uitest-big.bin")
                    try? FileManager.default.removeItem(at: url)
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                    do {
                        let handle = try FileHandle(forWritingTo: url)
                        try handle.truncate(atOffset: 3 << 30)
                        try handle.close()
                        let before = UITestHarness.footprintMB()
                        let peakBox = PeakBox(before)
                        let sampler = Task { @MainActor in
                            while !Task.isCancelled {
                                peakBox.value = max(peakBox.value, UITestHarness.footprintMB())
                                try? await Task.sleep(for: .milliseconds(100))
                            }
                        }
                        let started = Date()
                        let hash = try await Task.detached { try PrivateModelInstaller.sha256(of: url) }.value
                        sampler.cancel()
                        let peak = max(peakBox.value, UITestHarness.footprintMB())
                        UITestHarness.note(String(format: "HASH OK: 3072 MB in %.1f s, memory %d MB before, peak %d MB (%@)",
                                                  Date().timeIntervalSince(started), before, peak, String(hash.prefix(8))))
                    } catch {
                        UITestHarness.note("HASH FAILED: \(error.localizedDescription)")
                    }
                    try? FileManager.default.removeItem(at: url)
                }
        }
    }

    /// The model download (build 18): see RangedFetch.selfTest.
    struct RangedFetchHarness: View {
        var body: some View {
            Text("Model download test")
                .task { UITestHarness.note(await RangedFetch.selfTest()) }
        }
    }

    @MainActor final class PeakBox {
        var value: Int
        init(_ value: Int) { self.value = value }
    }

    /// The app's memory footprint (what the system counts toward its limit), in MB.
    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint >> 20) : -1
    }

    /// A plain test clip: moving color bands, H.264, written on the device.
    static func syntheticVideo(seconds: Int, width: Int, height: Int) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "uitest-clip.mp4")
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let fps = 15
        for frame in 0..<(seconds * fps) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = adaptor.pixelBufferPool else { break }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let row = CVPixelBufferGetBytesPerRow(buffer)
                let shade = UInt8((frame * 6) % 255)
                for y in 0..<height { memset(base + y * row, Int32((Int(shade) + y / 8) % 255), row) }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw VideoGIF.Failure.unreadable }
        return url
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

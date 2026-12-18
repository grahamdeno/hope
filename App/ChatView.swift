import SwiftUI
import SwiftData
import UIKit
import UniformTypeIdentifiers
import HopeCore

/// The one chat.
struct ChatView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    @Environment(AppNavigation.self) private var navigation
    @Query(filter: #Predicate<ChatMessage> { $0.isSetup == false }, sort: \ChatMessage.createdAt)
    private var messages: [ChatMessage]
    @Query private var relationships: [Relationship]
    @State private var draft = ""
    @State private var editing: ChatMessage?
    @State private var editText = ""
    /// Read to me (call menu): which shelf to pick from.
    @State private var readToMe: ReadToMeSheet.Shelf?
    @State private var showGallery = false
    /// The Found gallery: everything he sent her, shown or not.
    @State private var showFound = false
    /// The silent slideshow opened from the reading player.
    @State private var showListeningSlides = false
    @State private var showJobs = false
    /// A message to scroll to (from the gallery's "Show in chat").
    @State private var jumpTo: UUID?
    /// True while the newest text is on screen. Streaming only keeps the view pinned to the
    /// bottom in that case, so scrolling up to read earlier messages is never yanked back.
    @State private var nearBottom = true
    /// Where the chat is scrolled. The down arrow scrolls this to the bottom edge, which works
    /// however many lazy rows above the end have not been laid out yet.
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    /// Points left to the end, updated on every scroll frame. Kept in a box that SwiftUI doesn't
    /// watch, so scrolling never redraws the whole chat.
    @State private var bottomDistance = ChatScrollDistance()
    /// A photo he is about to send.
    @State private var pendingPhoto: Data?
    @State private var viewing: ViewedImage?
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase
    /// The + menu's create actions (captioned photo, comic, story, GIF), and what they open after.
    @State private var creatingCaption = false
    @State private var makingGIF = false
    @State private var creatingComic = false
    @State private var creatingStory = false
    /// GIF from the Create sheet: from her photos, from a link, or his GIFs gallery.
    /// Studio in the + panel: what to make (captioned photo, GIF, comic, story).
    @State private var askStudio = false
    @State private var askGIF = false
    @State private var linkingGIF = false
    @State private var showGIFs = false
    @State private var openedCaption: CaptionedPhoto?
    @State private var openedComic: Comic?
    @State private var openedStory: LiteratureStory?
    /// A chat image just copied into Studio > Captioned photos, open in the caption editor.
    @State private var captioning: CaptionedPhoto?
    /// The photo he picked "Make a moving clip" on; the sheet asks what she does.
    @State private var clipSource: ChatMessage?
    /// Something he shared that she posted, open full screen.
    @State private var viewingFound: ChatMessage?
    /// Paste a link: the clipboard text, handled by `quickLinkGrab` (one tap, no sheet).
    @State private var pastedLink: String?
    /// The + panel's Song, Link, Send her a book and Send later.
    @State private var plus = PlusMenuModel()
    /// The eye in the message box: photos and videos frosted while it's on.
    private var discreet: DiscreetMode { DiscreetMode.shared }
    /// Studio from her details sheet: captioned photo or a GIF.
    /// He typed a message that's only a link to a post or media file: offer to have her grab it.
    private var found: FoundMediaCenter { FoundMediaCenter.shared }

    private var herName: String {
        let name = relationships.first?.profile.herName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Hope" : name
    }

    /// Centered time lines (first message, and after a quiet hour) and which bubbles get a tail.
    private var timelineMarks: (stamped: Set<UUID>, tailed: Set<UUID>, turned: Set<UUID>) {
        let stamped = ChatTimeline.stamped(messages.map(\.createdAt))
        let rows = messages.map { message in
            ChatTimeline.Row(fromHim: message.role == .user,
                             isText: message.foundKindRaw == nil && message.imageScene == nil && !Self.isStashPicture(message)
                                 && (!message.text.isEmpty || chat.streamingID == message.id))
        }
        let tailed = ChatTimeline.tailed(rows, stamped: stamped)
        let turned = ChatTimeline.turns(rows)
        return (Set(stamped.map { messages[$0].id }), Set(tailed.map { messages[$0].id }), Set(turned.map { messages[$0].id }))
    }

    /// Which status is showing (not its live percentage), so the chat scrolls once per change.
    private var statusPhase: String {
        if chat.photoCheck != nil { return "check" }
        if chat.isRendering { return chat.renderInfo?.loading == false ? "steps" : "render" }
        return statusText ?? ""
    }

    /// The small capsule above the composer. Nil when nothing is actually queued or running,
    /// the same queue the Jobs screen shows.
    private var chatCapsuleNote: String? {
        if let studio = chat.backgroundStudioText { return studio }
        if ComicJobs.shared.anyRunning { return "Your comic is working in the background" }
        return JobCenter.shared.board.capsuleLine
    }

    /// The wait she is in before her words appear, when it has a name.
    private var waitStage: (stage: ChatStage, since: Date)? {
        chat.isGenerating || chat.isLoadingModel ? chat.stage : nil
    }

    /// One status line at a time, shown as the last row of the chat.
    private var statusText: String? {
        if chat.isLoadingModel { return "Waking her up…" }
        if chat.isLooking { return "She's looking at your photo…" }
        if chat.isPickingPhoto { return "She's picking a photo…" }
        // While a photo renders, its placeholder card shows the progress (ring, percent, time left).
        if chat.isRendering { return nil }
        // While her reply streams, the bubble itself shows it (and reading live text here would
        // redraw the whole chat on every token).
        if chat.isGenerating, chat.streamingID == nil { return "She's typing…" }
        return nil
    }

    /// Try again on a photo. The one already being made is left running. A different photo can be
    /// asked for while that one runs; it waits its turn instead of being refused.
    private func retryAction(_ message: ChatMessage) -> (() -> Void)? {
        if chat.currentLivePhoto == message.id { return nil }
        if chat.isBusy, chat.currentLivePhoto == nil { return nil }
        return { chat.retryPhoto(message, context: context, modelStore: modelStore) }
    }

    /// Retry from the Jobs screen's history (it needs this screen's models and data).
    private func setUpJobRetry() {
        let context = context, chat = chat, modelStore = modelStore, settings = settings, herName = herName
        // Comics saved with "Draw tonight" start when Night mode does.
        NightModeController.shared.onStart = {
            TonightComics.startAll(herName: herName, chat: chat, context: context, modelStore: modelStore, settings: settings)
            // Stories saved with "Write tonight" are written there too, one after another.
            TonightStories.shared.startAll(chat: chat, context: context, modelStore: modelStore, settings: settings)
        }
        JobCenter.shared.retry = { entry in
            switch entry.kind {
            case .chatPhoto:
                guard let message = ChatController.message(id: entry.id, context: context) else { return false }
                chat.retryPhoto(message, context: context, modelStore: modelStore)
                return true
            case .comic, .nightly:
                let id = entry.id
                var fetch = FetchDescriptor<Comic>(predicate: #Predicate { $0.id == id })
                fetch.fetchLimit = 1
                guard let comic = try? context.fetch(fetch).first else { return false }
                if ComicNext.action(pages: comic.pages, coverDrawn: comic.coverFileName != nil) == .write {
                    ComicJobs.shared.writeMissing(comic, herName: herName, chat: chat, context: context, modelStore: modelStore, settings: settings)
                } else {
                    ComicJobs.shared.drawAll(comic, chat: chat, context: context, modelStore: modelStore)
                }
                return true
            case .download:
                if entry.id == ModelStore.characterJobID {
                    modelStore.installCharacterModel()
                    return true
                }
                guard let model = HostedCatalog.all.first(where: { HostedModelStore.jobID($0) == entry.id }) else { return false }
                modelStore.hosted.download(model)
                return true
            case .chatGIF, .caption, .gif, .story:
                return false
            }
        }
    }

    /// The down arrow. The button stays until the scroll itself reaches the end (it used to hide
    /// first, so a scroll that didn't land left no button and no way back). Lazy rows above the
    /// end can grow as photos load, so a second pass finishes a jump that stopped short.
    private func jumpToLatest(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.3)) { scrollPosition.scrollTo(edge: .bottom) }
        let distance = bottomDistance
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard ChatJump.needsSecondPass(distance: distance.value) else { return }
            scrollPosition.scrollTo(edge: .bottom)
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    /// His own last message, with her reply after it, and she's free (N19).
    private func canAnswerInstead(_ message: ChatMessage) -> Bool {
        guard message.role == .user, !chat.isBusy,
              let lastHis = messages.last(where: { $0.role == .user }), lastHis.id == message.id else { return false }
        return messages.last?.role == .assistant && messages.last?.foundKindRaw == nil
    }

    var body: some View {
        // Split in two so the compiler can type-check the long modifier chain in time.
        lifecycle(viewers(creation(screen)))
    }

    private var screen: some View {
        Group {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            let marks = timelineMarks
                            ForEach(messages) { message in
                                if marks.stamped.contains(message.id) {
                                    ChatTimeLabel(date: message.createdAt)
                                } else if marks.turned.contains(message.id) {
                                    // Messages-style grouping: tight in a run, a gap when the sender changes.
                                    Color.clear.frame(height: 7)
                                }
                                Group {
                                    if message.foundKindRaw != nil {
                                        SwipeRow(onRegenerate: nil, onDelete: { chat.delete(message, context: context) }) {
                                        FoundMediaBubble(message: message) { viewingFound = message }
                                            .contextMenu(enabled: !discreet.isOn) {
                                                Button(message.hearted ? "Remove heart" : "Heart", systemImage: message.hearted ? "heart.slash" : "heart") {
                                                    chat.toggleHeart(message, context: context)
                                                }
                                                if message.foundKind != .video, ChatController.foundURL(message) != nil {
                                                    Button("Send to Captions", systemImage: "text.below.photo") {
                                                        captioning = ChatController.sendFoundToCaptions(message, context: context)
                                                    }
                                                }
                                                if let source = message.foundSourceURL {
                                                    Button("Copy link", systemImage: "link") {
                                                        UIPasteboard.general.string = source
                                                    }
                                                }
                                                Button("Delete", systemImage: "trash", role: .destructive) {
                                                    chat.delete(message, context: context)
                                                }
                                            }
                                        }
                                    } else if message.imageScene != nil || Self.isStashPicture(message) {
                                        // A picture from her secret stash has no scene: nothing to redraw or retry.
                                        let stash = message.imageScene == nil
                                        SwipeRow(onRegenerate: stash ? nil : regenerateAction(message), onDelete: { chat.delete(message, context: context) }) {
                                        PhotoBubble(message: message, progress: chat.renderProgress[message.id],
                                                    info: chat.renderInfo?.messageID == message.id ? chat.renderInfo : nil,
                                                    review: chat.photoCheck?.messageID == message.id ? chat.photoCheck : nil,
                                                    onReviewChoice: { chat.sayOnCheckedPhoto($0) },
                                                    onRetry: stash ? nil : retryAction(message))
                                            .contextMenu(enabled: !discreet.isOn) {
                                                if message.imageFileName != nil {
                                                    Button("Copy photo", systemImage: "doc.on.doc") {
                                                        // Copies to the clipboard only; Hope itself never saves or shares it.
                                                        if let url = ChatController.imageURL(message) {
                                                            if message.imageIsAnimated, let data = try? Data(contentsOf: url) {
                                                                UIPasteboard.general.setData(data, forPasteboardType: UTType.gif.identifier)
                                                            } else {
                                                                UIPasteboard.general.image = UIImage(contentsOfFile: url.path)
                                                            }
                                                        }
                                                    }
                                                }
                                                Button(message.hearted ? "Remove heart" : "Heart", systemImage: message.hearted ? "heart.slash" : "heart") {
                                                    chat.toggleHeart(message, context: context)
                                                }
                                                // Three at the top level; the rest under More.
                                                Menu("More", systemImage: "ellipsis.circle") {
                                                    if !message.text.isEmpty {
                                                        Button("Copy text", systemImage: "doc.on.doc") {
                                                            UIPasteboard.general.string = ImagePrompt.extractMarker(message.text).text
                                                        }
                                                    }
                                                    if let url = ChatController.imageURL(message), !message.imageIsAnimated {
                                                        Button("Send to Captions", systemImage: "text.below.photo") {
                                                            captioning = ChatController.sendToCaptions(url, request: message.imageRequest ?? "", recipeData: message.recipeData, context: context)
                                                        }
                                                    }
                                                    if ChatController.gifSourceURL(message) != nil {
                                                        Button("Make a GIF", systemImage: "square.stack.3d.forward.dottedline") {
                                                            chat.makeGIF(from: message, context: context, modelStore: modelStore, settings: settings)
                                                        }
                                                        Button("Make a moving clip", systemImage: "film.stack") {
                                                            clipSource = message
                                                        }
                                                    }
                                                    if message.imageFileName != nil, !stash {
                                                        Button("More like this", systemImage: "square.on.square") {
                                                            chat.moreLikeThis(message, context: context, modelStore: modelStore)
                                                        }
                                                        .disabled(chat.isBusy)
                                                    }
                                                    if message.imageSeed != nil {
                                                        Button("Keep this look", systemImage: "person.crop.circle.badge.checkmark") {
                                                            chat.keepLook(message, context: context)
                                                        }
                                                    }
                                                    if ChatController.lookKept {
                                                        Button("Forget kept look", systemImage: "person.crop.circle.badge.xmark") {
                                                            ChatController.forgetLook(context: context)
                                                        }
                                                    }
                                                    if !stash {
                                                        Button("Redraw", systemImage: "arrow.clockwise") {
                                                            chat.newLook(message, context: context, modelStore: modelStore)
                                                        }
                                                        .disabled(chat.isBusy)
                                                    }
                                                }
                                                Button("Delete", systemImage: "trash", role: .destructive) {
                                                    chat.delete(message, context: context)
                                                }
                                            }
                                        }
                                    } else {
                                        SwipeRow(onRegenerate: regenerateAction(message), onDelete: { chat.delete(message, context: context) }) {
                                        TextRow(message: message, isStreaming: chat.streamingID == message.id,
                                                tail: marks.tailed.contains(message.id)) {
                                            guard nearBottom else { return }
                                            var quiet = Transaction()
                                            quiet.disablesAnimations = true
                                            withTransaction(quiet) { proxy.scrollTo("bottom", anchor: .bottom) }
                                        }
                                            .contextMenu(enabled: !(discreet.isOn && message.attachmentFileName != nil)) {
                                                if message.role == .assistant {
                                                    Button(message.hearted ? "Remove heart" : "Heart", systemImage: message.hearted ? "heart.slash" : "heart") {
                                                        chat.toggleHeart(message, context: context)
                                                    }
                                                }
                                                if !message.text.isEmpty {
                                                    Button("Copy", systemImage: "doc.on.doc") {
                                                        UIPasteboard.general.string = ImagePrompt.extractMarker(message.text).text
                                                    }
                                                }
                                                if message.attachmentFileName != nil {
                                                    Button("Copy photo", systemImage: "photo.on.rectangle") {
                                                        if let url = ChatController.attachmentURL(message) { UIPasteboard.general.image = UIImage(contentsOfFile: url.path) }
                                                    }
                                                    if let url = ChatController.attachmentURL(message) {
                                                        Button("Send to Captions", systemImage: "text.below.photo") {
                                                            captioning = ChatController.sendToCaptions(url, request: "", context: context)
                                                        }
                                                    }
                                                    if ChatController.gifSourceURL(message) != nil {
                                                        Button("Make a GIF", systemImage: "square.stack.3d.forward.dottedline") {
                                                            chat.makeGIF(from: message, context: context, modelStore: modelStore, settings: settings)
                                                        }
                                                        Button("Make a moving clip", systemImage: "film.stack") {
                                                            clipSource = message
                                                        }
                                                    }
                                                }
                                                Button("Edit", systemImage: "pencil") {
                                                    editText = message.text
                                                    editing = message
                                                }
                                                Button("Delete", systemImage: "trash", role: .destructive) {
                                                    chat.delete(message, context: context)
                                                }
                                            }
                                        }
                                    }
                                }
                                .overlay(alignment: .bottomLeading) {
                                    if message.hearted {
                                        Image(systemName: "heart.fill").font(.caption2).foregroundStyle(Theme.heart)
                                            .padding(4).background(Color(white: 0.1), in: .circle)
                                            .offset(x: -4, y: 6)
                                            .accessibilityLabel("Hearted")
                                    }
                                }
                                .onTapGesture(count: 2) {
                                    // Double-tap hearts her messages and photos, like a tapback.
                                    if message.role == .assistant { chat.toggleHeart(message, context: context) }
                                }
                                .id(message.id)
                            }
                            if canRegenerate {
                                Button {
                                    chat.regenerate(context: context, modelStore: modelStore, settings: settings)
                                } label: {
                                    Label("Regenerate", systemImage: "arrow.clockwise")
                                        .font(.footnote)
                                }
                                .buttonStyle(.bordered)
                                .tint(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if statusText != nil || waitStage != nil {
                                // Inline at the end of the list, never over it: his last message
                                // stays visible just above.
                                // Her side: the three dots for the first seconds and while she writes; a
                                // named wait (waking up, reading the chat, a model being prepared) shows
                                // the wait card in their place. Photo progress lives in its own card.
                                ChatWaitRow(stage: waitStage, progress: chat.prefill, status: statusText ?? "She's getting ready")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                                .id("status")
                                .transition(.opacity)
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding()
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .defaultScrollAnchor(.bottom)
                    .scrollPosition($scrollPosition)
                    .overlay(alignment: .bottom) {
                        // Scrolled up: a round down arrow brings him back to her latest message.
                        if !nearBottom {
                            Button {
                                jumpToLatest(proxy)
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .frame(width: ChatJump.visualSize, height: ChatJump.visualSize)
                                    .modifier(GlassField(cornerRadius: ChatJump.visualSize / 2))
                                    // The finger target is bigger than the drawn circle, and all of it
                                    // takes the tap (glass alone may not).
                                    .frame(width: ChatJump.hitSize, height: ChatJump.hitSize)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Back to the latest message")
                            .padding(.bottom, 2)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: nearBottom)
                    .onScrollGeometryChange(for: Double.self) { geometry in
                        ChatJump.distanceFromBottom(visibleMaxY: geometry.visibleRect.maxY,
                                                    contentHeight: geometry.contentSize.height)
                    } action: { _, distance in
                        bottomDistance.value = distance
                        let isNear = ChatJump.isNearBottom(distance: distance, wasNear: nearBottom)
                        if nearBottom != isNear { nearBottom = isNear }
                    }
                    .onChange(of: messages.count) {
                        // A new message (his or hers) always brings the bottom into view, once.
                        nearBottom = true
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .onChange(of: statusPhase) {
                        // Any status (waking, typing, picking, rendering) keeps the end in view.
                        nearBottom = true
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                    .onChange(of: jumpTo) {
                        guard let id = jumpTo else { return }
                        nearBottom = false
                        // After the gallery sheet has gone, so the scroll isn't lost under it.
                        Task {
                            try? await Task.sleep(for: .milliseconds(450))
                            withAnimation { proxy.scrollTo(id, anchor: .center) }
                            jumpTo = nil
                        }
                    }
                }
                if let error = chat.errorText {
                    HStack(alignment: .firstTextBaseline) {
                        Text(error).font(.footnote).foregroundStyle(.red)
                            .onTapGesture { chat.dismissError() }
                            .accessibilityHint("Tap to dismiss")
                        Spacer()
                        if chat.canRetry, !chat.isBusy, messages.last?.role == .user {
                            Button {
                                chat.retry(context: context, modelStore: modelStore, settings: settings)
                            } label: {
                                Label("Retry", systemImage: "arrow.clockwise").font(.footnote.bold())
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.horizontal)
                }
                // His last message went unanswered (Hope was closed mid-reply, say): one tap to have her
                // answer (design review 2, N26). Shown only when she's idle and nothing is waiting.
                if chat.errorText == nil, !chat.isBusy, !chat.isLoadingModel, !chat.replyQueued,
                   let last = messages.last, last.role == .user {
                    TimelineView(.periodic(from: .now, by: 5)) { timeline in
                        if timeline.date.timeIntervalSince(last.createdAt) > 30 {
                            HStack(alignment: .firstTextBaseline) {
                                Text("She didn't get to answer.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Answer now") {
                                    chat.regenerate(context: context, modelStore: modelStore, settings: settings)
                                }
                                .font(.footnote.bold())
                                .buttonStyle(.bordered)
                            }
                            .padding(.horizontal)
                        }
                    }
                }
                if chat.undoable != nil {
                    HStack {
                        Text("Message deleted").font(.footnote)
                        Spacer()
                        Button("Undo") {
                            withAnimation { chat.undoDelete(context: context) }
                        }
                        .font(.footnote.bold())
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(Theme.surfaceToast, in: .capsule)
                    .padding(.horizontal)
                    .padding(.bottom, 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if showLookOffer {
                    LookReferenceOffer()
                }
                // What he shared to Hope while she fetches it, or why it didn't work.
                if let working = found.working {
                    Label("\(herName): \(working)", systemImage: "link")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Theme.surfaceRaised, in: .capsule)
                        .padding(.top, 2)
                } else if let saved = found.savedNote {
                    // Quiet: a small mark for a moment, no message in the chat and no notification.
                    Label(saved, systemImage: "checkmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Theme.surfaceRaised, in: .capsule)
                        .padding(.top, 2)
                        .transition(.opacity)
                } else if let failure = found.failure {
                    HStack(alignment: .firstTextBaseline) {
                        Text(failure).font(.footnote).foregroundStyle(.red)
                        Spacer()
                        Button("OK") { found.dismissFailure() }.font(.footnote.bold())
                    }
                    .padding(.horizontal)
                }
                PlusNoteLine(model: plus, herName: herName)
                // Studio work keeps going while he chats (t135u); a small note says so.
                // The line is read again each second from the live queue. It used to be captured
                // once, so it could still say "1 job waiting" after Jobs had nothing queued.
                if chat.backgroundStudioText != nil || ComicJobs.shared.anyRunning || !JobCenter.shared.board.queue.isEmpty {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        if let note = chatCapsuleNote {
                            // A quiet gray line, like a Messages status, not a pill.
                            Button { showJobs = true } label: {
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 2)
                            .accessibilityLabel(note + ". Opens Jobs.")
                        }
                    }
                }
                photoDownloadNote
                Composer(text: $draft, focused: $focused, isGenerating: chat.chatOwnBusy, onSend: {
                    if pendingPhoto == nil, FoundMedia.loneMediaLink(draft) != nil {
                        // Only a link to a post or a media file: straight to Found, no question.
                        pastedLink = draft
                        draft = ""
                        return
                    }
                    if let photo = pendingPhoto {
                        chat.send(draft, photo: photo, context: context, modelStore: modelStore, settings: settings)
                        pendingPhoto = nil
                    } else if let text = PhotoAsk.outgoing(draft, armed: chat.photoArmed) {
                        chat.send(text, context: context, modelStore: modelStore, settings: settings)
                    }
                    draft = ""
                }, onStop: { chat.stopChat() }, attach: attachControls, allowsQueue: true, create: createActions,
                         onPasteLink: pasteLinkTapped, photoArmed: Binding(get: { chat.photoArmed }, set: { chat.photoArmed = $0 }), canAskPhoto: modelStore.imageState == .ready,
                         discreet: true, onMood: { sendText($0) },
                         waitingNote: chat.waitingForPhoto ? "She'll answer after this photo" + (chat.photoTimeLeft.map { " · \($0)" } ?? "") : nil,
                         onAnswerNow: chat.waitingForPhoto ? { chat.answerNow(context: context, modelStore: modelStore, settings: settings) } : nil)
            }
            .sheet(isPresented: $showJobs) {
                NavigationStack {
                    JobsView()
                        .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { showJobs = false } } }
                }
            }
            .onAppear(perform: setUpJobRetry)
            // "Show in chat" from her details page.
            .onChange(of: navigation.jumpTo, initial: true) {
                guard let id = navigation.jumpTo else { return }
                navigation.jumpTo = nil
                jumpTo = id
            }
            // A round action on her details sheet, done once the sheet has gone.
            .onChange(of: navigation.detailsAction) { _, action in
                guard let action else { return }
                navigation.detailsAction = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    switch action {
                    case .askPhoto:
                        // Arms the camera button: his next message is the photo request.
                        if modelStore.imageState == .ready { chat.photoArmed = true }
                        focused = true
                    case .story:
                        creatingStory = true
                    case .voiceCall:
                        CallCenter.shared.start(.voice, chat: chat, context: context, modelStore: modelStore, settings: settings)
                    case .videoCall:
                        CallCenter.shared.start(.video, chat: chat, context: context, modelStore: modelStore, settings: settings)
                    }
                }
            }
            // Her photo model finished downloading: the newest photo asked for meanwhile is drawn now.
            .onChange(of: modelStore.imageState == .ready) { _, ready in
                guard ready, let waiting = messages.last(where: {
                    $0.imageScene != nil && $0.imageFileName == nil && $0.imageNote == ChatController.photoModelNotReadyNote
                }) else { return }
                chat.retryPhoto(waiting, context: context, modelStore: modelStore)
            }
            // Messages-style header (his reference): no title and no solid bar. The round back button,
            // her picture centered in the same row, and the round call button sit right under the
            // status bar; her name card overlaps the picture's bottom edge. The chat scrolls under a
            // soft, blurred top. Swiping back still works (ChatHome.swift re-enables the edge swipe).
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) { topInset }
            // Two fingers tapped anywhere frosts every photo and video at once.
            .background(DiscreetPanicTap())
            .sheet(item: $readToMe) { shelf in ReadToMeSheet(shelf: shelf) }
            .fullScreenCover(isPresented: Binding(
                get: { CallCenter.shared.presented },
                set: { if !$0 { CallCenter.shared.closed() } }
            )) {
                CallView()
            }
            // The + by the text box: what used to start in Studio.
        }
    }

    /// The header row and the reading bar, kept out of the body so it type-checks quickly.
    private var topInset: some View {
        VStack(spacing: 0) {
            ChatTopBar(back: { dismiss() }) {
                // Call her, in the gear's old place (Settings now lives on her details page).
                // Laid out like the FaceTime menu in Messages.
                Menu {
                    Section {
                        Button("Voice call", systemImage: "phone") {
                            CallCenter.shared.start(.voice, chat: chat, context: context, modelStore: modelStore, settings: settings)
                        }
                        Button("Video call", systemImage: "video") {
                            CallCenter.shared.start(.video, chat: chat, context: context, modelStore: modelStore, settings: settings)
                        }
                    }
                    Section("Read to me") {
                        Button("Read a story", systemImage: "book") { readToMe = .stories }
                        Button("Read from her library", systemImage: "books.vertical") { readToMe = .library }
                    }
                } label: { ChatRoundIcon(name: "video") }
                    .accessibilityLabel("Call her")
            }
            ReadAloudBar()
        }

    }

    /// Everything he can make from the + sheet, and her galleries.
    private func creation(_ content: some View) -> some View {
        content
            .navigationDestination(isPresented: $creatingCaption) { CaptionEditor(photo: nil) }
            .navigationDestination(isPresented: $makingGIF) {
                GIFMakerView { made in
                    makingGIF = false
                    openedCaption = made
                }
            }
            .navigationDestination(item: $openedCaption) { CaptionEditor(photo: $0) }
            .navigationDestination(isPresented: $linkingGIF) {
                GIFFromLinkView { made in
                    linkingGIF = false
                    openedCaption = made
                }
            }
            .navigationDestination(isPresented: $showGIFs) { CaptionedPhotosView(shelf: .gifs) }
            .modifier(PlusMenuSheets(model: plus, herName: herName, send: sendText))
            .confirmationDialog("Studio", isPresented: $askStudio, titleVisibility: .visible) {
                // Each opens once this menu has gone, like a row picked on the + panel.
                Button("Captioned photo") { afterStudioMenu { creatingCaption = true } }
                Button("GIF") { afterStudioMenu { askGIF = true } }
                Button("Comic") { afterStudioMenu { creatingComic = true } }
                Button("After Dark story") { afterStudioMenu { creatingStory = true } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Make a GIF", isPresented: $askGIF, titleVisibility: .visible) {
                Button("From her photos") { makingGIF = true }
                Button("From a link") { linkingGIF = true }
                Button("Your GIFs") { showGIFs = true }
                Button("Cancel", role: .cancel) {}
            }
            .navigationDestination(item: $openedComic) { ComicEditor(comic: $0) }
            .navigationDestination(item: $openedStory) { LiteratureReader(story: $0) }
            .sheet(isPresented: $creatingComic) {
                NewComicSheet { comic in
                    creatingComic = false
                    openedComic = comic
                }
            }
            .sheet(isPresented: $creatingStory) {
                LiteratureComposeView { story in
                    creatingStory = false
                    openedStory = story
                }
            }
            .sheet(isPresented: $showFound) {
                NavigationStack {
                    FoundGalleryView(herName: herName) { showFound = false }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { ReadAloudBar() }
            }
            .sheet(isPresented: $showGallery) {
                NavigationStack {
                    ChatGalleryView { id in
                        showGallery = false
                        jumpTo = id
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { ReadAloudBar() }
            }
            .fullScreenCover(isPresented: $showListeningSlides) { ListeningSlideshow() }
            .onChange(of: ReadAloudCenter.shared.lookRequest) {
                // The reading player's eye button, from the chat or the reader: she keeps reading.
                guard let look = ReadAloudCenter.shared.lookRequest else { return }
                ReadAloudCenter.shared.lookRequest = nil
                switch look {
                case .found: showFound = true
                case .photos: showGallery = true
                case .slideshow: showListeningSlides = true
                }
            }
    }

    /// Full-screen viewers, the link paste, and the edit sheets.
    private func viewers(_ content: some View) -> some View {
        content
            .environment(\.openImage) { viewing = $0 }
            .fullScreenCover(item: $viewing) { item in
                let hers = messages.filter { $0.role == .assistant && $0.imageFileName != nil }.reversed()
                let attachments = messages.filter { $0.attachmentFileName != nil }.reversed()
                let source = item.messageID == nil ? attachments : hers
                let gallery = source.compactMap { message -> GalleryItem? in
                    let name = item.messageID == nil ? message.attachmentFileName : message.imageFileName
                    guard let name else { return nil }
                    return GalleryItem(id: message.id, fileName: name, date: message.createdAt, hearted: message.hearted,
                                       animated: message.imageIsAnimated, canKeepLook: message.imageSeed != nil)
                }
                // A photo that was just deleted is gone from the chat, so it must not come back as a
                // blank page. The one-photo fallback is only for a file that is still there.
                let pages = gallery.isEmpty && FileManager.default.fileExists(atPath: item.url.path)
                    ? [GalleryItem(id: item.messageID ?? UUID(), fileName: item.url.lastPathComponent, date: .now, canKeepLook: item.messageID != nil)]
                    : gallery
                let start = pages.firstIndex { $0.id == item.messageID || Storage.imagesDirectory.appending(path: $0.fileName).path == item.url.path } ?? 0
                GalleryPager(items: pages, index: start,
                             onJump: { id in viewing = nil; jumpTo = id },
                             onHeart: { id in
                                 if let message = messages.first(where: { $0.id == id }) { chat.toggleHeart(message, context: context) }
                             },
                             onKeepLook: { id in
                                 if let message = messages.first(where: { $0.id == id }) { chat.keepLook(message, context: context) }
                             },
                             onDelete: item.messageID == nil ? nil : { id in
                                 // Her photo and its caption are one message, so this is the chat's delete.
                                 if let message = messages.first(where: { $0.id == id }) { chat.delete(message, context: context) }
                             },
                             onUndo: { withAnimation { chat.undoDelete(context: context) } },
                             showsUndo: item.messageID != nil && chat.undoable != nil,
                             onClose: { viewing = nil })
            }
            .fullScreenCover(item: $viewingFound) { message in
                FoundMediaViewer(message: message) { viewingFound = nil }
                    // Clear, so swiping a video or GIF down shows this page coming back underneath.
                    .presentationBackground(.clear)
            }
            .quickLinkGrab(pasted: $pastedLink, herName: herName) { url in
                found.grab(url, context: context)
            }
            .sheet(item: $captioning) { photo in
                NavigationStack {
                    CaptionEditor(photo: photo)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Done") { captioning = nil } }
                        }
                }
            }
            .sheet(item: $clipSource) { source in
                MotionClipSheet(warm: !chat.isFirstLoad(modelStore.imageSpec.kind, modelStore: modelStore)) { pose in
                    clipSource = nil
                    chat.makeGIF(from: source, pose: pose, context: context, modelStore: modelStore, settings: settings)
                } onCancel: {
                    clipSource = nil
                }
            }
            .sheet(item: $editing) { message in
                NavigationStack {
                    VStack(spacing: 12) {
                        TextEditor(text: $editText)
                        // Editing his last message is usually a resend (design review 2, N19): one tap has
                        // her answer the new words, replacing her reply after it. Never automatic.
                        if canAnswerInstead(message) {
                            Button {
                                chat.edit(message, to: editText, context: context)
                                editing = nil
                                chat.regenerate(context: context, modelStore: modelStore, settings: settings)
                            } label: {
                                Text("Save and have her answer this instead")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .tint(Theme.accent)
                            Text("Her reply after it is replaced.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                        .padding()
                        .navigationTitle("Edit message")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = nil } }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save") {
                                    chat.edit(message, to: editText, context: context)
                                    editing = nil
                                }
                            }
                        }
                }
                .presentationDetents([.medium, .large])
            }
    }

    /// Start-up work, her timed posts, and what happens when Hope comes back or goes away.
    private func lifecycle(_ content: some View) -> some View {
        content
            .task {
                _ = await chat.ensureLoaded(modelStore: modelStore, settings: settings)
            }
            .task {
                // Anything he sent with Share > Hope while the app was closed (kept quietly).
                FoundLibrary.migrateAll(context: context)
                // Once: newer saves of a link already in Found go (his request); the oldest stays.
                let removed = FoundLibrary.shared.removeDuplicatesOnce(context: context)
                if removed > 0 { found.note("Removed \(removed) duplicate\(removed == 1 ? "" : "s") from Found") }
                found.checkInbox(context: context)
            }
            .task {
                // She shows him one saved item now and then, as her own message: on the Settings
                // frequency, while Hope is open, never mid-reply or mid-render, and not while he is
                // typing. The first look is after Hope has settled; back from away, within a minute.
                try? await Task.sleep(for: .seconds(FoundPacing.settleAfterOpening))
                while !Task.isCancelled {
                    if UIApplication.shared.applicationState == .active, draft.isEmpty {
                        await FoundLibrary.shared.share(chat: chat, context: context, onlyIfDue: true)
                    }
                    try? await Task.sleep(for: .seconds(60))
                }
            }
            .task {
                // While Hope is open: what she wrote first shows up on time, the next one gets ready
                // while he's away from the keyboard, and older messages get their embeddings.
                NightlyComicScheduler.shared.appBecameActive(chat: chat, context: context, modelStore: modelStore, settings: settings)
                DayReviewScheduler.shared.appBecameActive(chat: chat, context: context, modelStore: modelStore, settings: settings)
                MorningPrep.shared.attach(container: context.container, chat: chat, modelStore: modelStore, settings: settings)
                MorningPrep.shared.showIfDue(chat: chat, context: context)
                if InitiativeStore.settings.enabled { _ = await InitiativeNotifications.requestPermission() }
                found.onPage = { url in readSharedPage(url) }
                var minute = 0
                while !Task.isCancelled {
                    // Discreet mode's home zone: walking out the door frosts the chat (every 3 minutes).
                    if minute % 3 == 0 { await DiscreetMode.shared.checkPlace() }
                    minute += 1
                    sendDueLater()
                    MorningPrep.shared.showIfDue(chat: chat, context: context)
                    chat.initiativeTick(context: context, modelStore: modelStore, settings: settings)
                    chat.callPrepTick(context: context, modelStore: modelStore, settings: settings)
                    await WorldContextCenter.shared.refreshIfStale()
                    if !chat.isBusy { await chat.backfillEmbeddings(context: context) }
                    try? await Task.sleep(for: .seconds(60))
                }
            }
            .onChange(of: scenePhase) {
                if scenePhase == .active {
                    Task { await DiscreetMode.shared.checkPlace() }
                    ComicJobs.shared.appBack()
                    Task { await WorldContextCenter.shared.refreshIfStale() }
                    modelStore.hosted.resumePending(); modelStore.resumeCharacterIfPending()
                    chat.resumeAfterBackground(context: context, modelStore: modelStore, settings: settings)
                    MorningPrep.shared.showIfDue(chat: chat, context: context)
                    chat.deliverDue(context: context)
                    sendDueLater()
                    found.checkInbox(context: context)
                    InitiativeNotifications.clearBadge()
                    NightlyComicScheduler.shared.appBecameActive(chat: chat, context: context, modelStore: modelStore, settings: settings)
                    DayReviewScheduler.shared.appBecameActive(chat: chat, context: context, modelStore: modelStore, settings: settings)
                } else {
                    if scenePhase == .background {
                        DiscreetMode.shared.appLeft()
                        ComicJobs.shared.appLeft()
                        NightlyComicScheduler.shared.appGoingToBackground()
                        DayReviewScheduler.shared.appGoingToBackground()
                        MorningPrep.shared.schedule()
                    }
                    chat.stopBackgroundWork()
                }
            }
            .onChange(of: draft) { old, new in
                chat.stopBackgroundWork()
                // A media link pasted into the empty text box goes to Found at once (his request:
                // no Send tap, no question). Typing never triggers this: only a paste adds a whole link.
                if pendingPhoto == nil, old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   new.count - old.count > 8, FoundMedia.loneMediaLink(new) != nil {
                    pastedLink = new
                    draft = ""
                }
            }
    }

    /// Send later: whatever's due goes now, in order.
    private func sendDueLater() {
        for item in SendLater.takeDue() { sendText(item.text) }
    }

    /// The link button beside the +: one tap, no sheet. Same routing as + > Link: a photo, GIF or video
    /// link goes to Found (duplicates skipped, "Saved to Found" note); any other
    /// page she reads when Read links I send is on, otherwise it goes to Found too (its shared picture).
    private func pasteLinkTapped(_ text: String) {
        if FoundMedia.loneMediaLink(text) == nil, LinkReader.enabled,
           let url = LinkPage.readableURL(text) ?? FoundMedia.firstLink(in: text) {
            readSharedPage(url)
            return
        }
        pastedLink = text
    }

    /// A page he shared to Hope with no photo or video in it: she reads it (Read links I send is on).
    private func readSharedPage(_ url: URL) {
        plus.reading = true
        Task { @MainActor in
            defer { plus.reading = false }
            do {
                let page = try await LinkReader.read(url)
                WorldContextCenter.shared.rememberSent(page.noteLine, hours: LinkPage.keepHours)
                sendText(LinkPage.chatText(title: page.title, url: page.url))
            } catch {
                plus.failure = error.localizedDescription
            }
        }
    }

    /// While her photo model is still downloading (chat opens before it), a small line says how far
    /// along it is, or that it stopped, with Try again.
    @ViewBuilder
    private var photoDownloadNote: some View {
        switch modelStore.imageState {
        case .downloading(let fraction):
            Label("Getting her photos ready… \(Int(fraction * 100))%", systemImage: "arrow.down.circle")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Theme.surfaceRaised, in: .capsule)
                .padding(.top, 2)
        case .checking:
            Label("Checking her photos…", systemImage: "checkmark.shield")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Theme.surfaceRaised, in: .capsule)
                .padding(.top, 2)
        case .failed:
            HStack(alignment: .firstTextBaseline) {
                Text("Her photos stopped downloading.").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("Try again") { modelStore.retryImage() }.font(.footnote.bold())
            }
            .padding(.horizontal)
        case .missing, .ready:
            EmptyView()
        }
    }

    /// Regenerate is offered on her messages only, and not while she's busy.
    /// A picture or GIF she sent from her secret stash (its file name starts with "stash-"; it has no
    /// scene because nothing was drawn). It shows as her photo, not as a plain text row.
    static func isStashPicture(_ message: ChatMessage) -> Bool {
        message.role == .assistant && message.foundKindRaw == nil && message.imageFileName?.hasPrefix("stash-") == true
    }

    private func regenerateAction(_ message: ChatMessage) -> (() -> Void)? {
        guard message.role == .assistant, !chat.isBusy else { return nil }
        return { chat.regenerate(message, context: context, modelStore: modelStore, settings: settings) }
    }

    private func afterStudioMenu(_ open: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: open)
    }

    /// The + panel's own rows after Camera and Photos: Studio first (the one door to making things: captioned
    /// photo, GIF, comic, story), then what the chat adds. Opening Studio loads no model; work starts only in
    /// the screen he picks.
    private var createActions: [ComposerAction] {
        [ComposerAction(title: "Studio", systemImage: "paintbrush.pointed.fill",
                        subtitle: "Captioned photo, GIF, comic or story", tint: .purple) { askStudio = true }]
            + plus.actions(herName: herName)
    }

    /// His message, sent as if he typed it (Song, Link, Send her a book, Send later).
    private func sendText(_ text: String) {
        chat.send(text, context: context, modelStore: modelStore, settings: settings)
    }

    private var attachControls: AttachControls {
        AttachControls(
            pendingPhoto: $pendingPhoto,
            visionState: modelStore.visionState,
            visionSizeText: ByteCountFormatter.string(fromByteCount: modelStore.visionSpec.sizeBytes, countStyle: .file),
            onNeedVision: { modelStore.startVisionDownload() }
        )
    }

    /// After her first photo, offer "Her look from a photo" once.
    private var showLookOffer: Bool {
        guard let relationship = relationships.first,
              relationship.lookRefs.isEmpty, !relationship.lookReferenceOffered else { return false }
        return messages.contains { $0.imageFileName != nil }
    }

    private var canRegenerate: Bool {
        !chat.isBusy && messages.last?.role == .assistant && messages.last?.foundKindRaw == nil
    }
}

/// Three dots lit in turn inside her gray bubble, on her side of the chat. The lit dot steps a few
/// times a second (no per-frame timeline), so the dots cost almost nothing while the phone is busy.
struct TypingBubble: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { timeline in
            let lit = Int(timeline.date.timeIntervalSinceReferenceDate / 0.4) % 3
            let ink = ChatColors.foreground(outgoing: false, colorScheme)
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(ink.opacity(index == lit ? 0.85 : 0.35))
                        .frame(width: 8, height: 8)
                        .scaleEffect(index == lit ? 1.05 : 0.8)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: lit)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(ChatColors.incoming(colorScheme), in: .rect(cornerRadius: 18))
        }
        .accessibilityElement(children: .ignore)
    }
}


/// Points left to the end of the chat. A plain reference, not observed, so updating it on every
/// scroll frame never redraws the chat.
final class ChatScrollDistance {
    var value: Double = 0
}

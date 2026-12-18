import SwiftUI
import SwiftData
import UIKit
import HopeCore

/// Where the one navigation stack can go: the chat, and her details page behind her name.
enum AppRoute: Hashable {
    case chat, details
}

/// The app's one navigation stack, Messages-style: the room list underneath, the chat on top of
/// it, and her details page above the chat. Also a chat message to scroll to after "Show in chat".
@MainActor
@Observable
final class AppNavigation {
    /// Opens straight into the chat; the back chevron goes down to the room list.
    var path: [AppRoute] = [.chat]
    /// The chat scrolls to this message once, then clears it.
    var jumpTo: UUID?
    /// Her details, open as a glass sheet over the chat (tap the name card).
    var showingDetails = false
    /// A round action on her details sheet, for the chat to carry out once the sheet closes.
    var detailsAction: DetailsAction?

    enum DetailsAction: Equatable {
        /// Puts a photo request in the text box (he sends it, or changes it first).
        case askPhoto
        /// Starts a voice or video call with her (the chat's call menu).
        case voiceCall, videoCall
        /// Opens a new story.
        case story
    }

    /// Back to the chat (closing her details and anything opened from it), scrolled to `id`.
    func showInChat(_ id: UUID?) {
        jumpTo = id
        showingDetails = false
        path = [.chat]
    }
}

/// The root: the room list, with the chat pushed on top of it.
struct ChatHome: View {
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        NavigationStack(path: $navigation.path) {
            RoomListView()
                .navigationDestination(for: AppRoute.self) { route in
                    switch route {
                    case .chat: ChatView()
                    case .details: HerDetailsView()
                    }
                }
        }
    }
}

/// Her name as he set it, else "Hope".
struct HerName {
    static func of(_ relationships: [Relationship]) -> String {
        let name = relationships.first?.profile.herName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Hope" : name
    }
}

/// Her round picture: the first of her reference photos, else her initials, like a contact.
struct HerAvatar: View {
    @Query private var relationships: [Relationship]
    let size: CGFloat
    @State private var image: UIImage?

    private var fileName: String? { relationships.first?.lookRefs.first?.fileName }

    private var initials: String {
        let words = HerName.of(relationships).split(separator: " ").prefix(2)
        return words.compactMap(\.first).map(String.init).joined().uppercased()
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [Color(white: 0.62), Color(white: 0.42)], startPoint: .top, endPoint: .bottom)
                Text(initials)
                    .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: fileName) {
            guard let fileName else { image = nil; return }
            let url = Storage.imagesDirectory.appending(path: fileName)
            let side = size * 3
            image = await Task.detached(priority: .userInitiated) {
                UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: side, height: side))
            }.value
        }
    }
}

/// The room he picked, if it still exists.
struct PickedRoom {
    static func of(_ rooms: [Room], id: UUID?) -> Room? {
        guard let id else { return nil }
        return rooms.first { $0.id == id }
    }
}

/// Under her picture, Messages-style: her name with a chevron in a rounded glass pill, and the room
/// he picked on a second line. Tapping it opens her details page. The chat scrolls under it.
/// A round glass button face, the size of the system's iOS 26 bar buttons.
struct ChatRoundIcon: View {
    let name: String
    static let size: CGFloat = 44

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: Self.size, height: Self.size)
            .modifier(GlassField(cornerRadius: Self.size / 2))
            .contentShape(Circle())
    }
}

/// The chat's top row, Messages-style: round back button, her picture and name card in the middle,
/// round call button. No bar behind it: the chat shows through a blur that fades out downward.
struct ChatTopBar<Trailing: View>: View {
    let back: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ZStack(alignment: .top) {
            // Middle first, full width, so the whole strip stays one wide tap target for her details.
            ChatNamePill()
            HStack(alignment: .top) {
                Button(action: back) { ChatRoundIcon(name: "chevron.left") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")
                Spacer(minLength: 0)
                trailing()
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 4)
        .background(alignment: .top) {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(LinearGradient(
                    stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.55), .init(color: .clear, location: 1)],
                    startPoint: .top, endPoint: .bottom
                ))
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
    }
}

struct ChatNamePill: View {
    /// Her photo's size, as in Messages.
    static let avatar: CGFloat = 58
    /// How far the pill's top edge tucks up behind her photo.
    static let tuck: CGFloat = 10
    @Environment(AppNavigation.self) private var navigation
    @Environment(ChatController.self) private var chat
    @Environment(\.modelContext) private var context
    @State private var editingMood: Room?
    @State private var talk = TalkModeCenter.shared
    @State private var cloud = ThinkingCloudCenter.shared
    @Query private var relationships: [Relationship]
    @Query(sort: [SortDescriptor(\Room.order), SortDescriptor(\Room.createdAt)]) private var rooms: [Room]

    var body: some View {
        let room = PickedRoom.of(rooms, id: chat.selectedRoomID)
        // Messages-style header: her photo, then a name card (bold name with a chevron, the room
        // under it) in rounded glass. The whole strip across the top is the button (his request: a wide target, so a tap
        // near the card never falls through to a photo underneath).
        Button { navigation.showingDetails = true } label: {
          // Messages (iOS 26) contact header, matched to his own Messages app: a ~58 pt photo, centered,
          // layered over the top edge of a Liquid Glass card (rounded rectangle, not a capsule).
          VStack(spacing: -Self.tuck) {
            HerAvatar(size: Self.avatar)
                .zIndex(1)
            VStack(spacing: 0) {
                nameRow
                secondLine(room)
            }
            .padding(.horizontal, 13)
            // Room on top for the bit of the photo that sits over the pill, so the name stays clear.
            .padding(.top, 5 + Self.tuck)
            .padding(.bottom, 5)
            // About one and a half times her photo's width, wider only when the text needs it.
            .frame(minWidth: Self.avatar * 1.45)
            // Translucent glass: the chat blurs and shows through, as in Messages.
            .modifier(GlassField(cornerRadius: 19))
            .zIndex(0)
          }
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Long-press: Thoughtful first (his hard switch, as a mood), then the room's moods in one tap, or the
        // mood sheet. Picking any mood ends Thoughtful (his approved mockup, 2026-12-10).
        .contextMenu {
            Button(talk.hardThoughtful ? "End thoughtful talk" : "Thoughtful",
                   systemImage: talk.hardThoughtful ? "xmark" : "lightbulb.max.fill") {
                talk.toggleHardThoughtful()
            }
            if let room {
                Section("Mood in the \(room.name.lowercased())") {
                    ForEach(MoodChip.all) { chip in
                        let current = !talk.hardThoughtful && Rooms.cleanMood(room.mood) == chip.text
                        Button(chip.label, systemImage: current ? "checkmark" : "circle") {
                            if talk.hardThoughtful { talk.toggleHardThoughtful() }
                            chat.setRoomMood(room, to: chip.text, context: context)
                        }
                    }
                }
                Button("Edit mood…", systemImage: "slider.horizontal.3") { editingMood = room }
                if !room.mood.isEmpty {
                    Button("Clear mood", systemImage: "xmark", role: .destructive) {
                        chat.setRoomMood(room, to: "", context: context)
                    }
                }
            }
        }
        .sheet(item: $editingMood) { room in RoomMoodSheet(room: room) }
        .sheet(isPresented: Binding(get: { navigation.showingDetails }, set: { navigation.showingDetails = $0 }),
               // Only when the sheet itself closes. A full-screen photo opened from it also fires
               // onDisappear here, and flipping this then moved the model guide out from under it.
               onDismiss: { ModelGuideCenter.shared.settingsVisible = false }) {
            NavigationStack { HerDetailsView(inSheet: true) }
                .modifier(GlassSheet())
                // Her settings live on this sheet now, so the model guide shows from here while it's open.
                .modifier(ModelGuideHost(inSettings: true))
                .onAppear { ModelGuideCenter.shared.settingsVisible = true }
        }
        .accessibilityLabel(pillLabel(room))
        .accessibilityHint("Touch and hold to change her mood or start thoughtful talk.")
    }
}

extension ChatNamePill {
    /// Her name, the discreet-mode mark when it's on, and the chevron. Its own view so the pill type-checks quickly.
    var nameRow: some View {
        HStack(spacing: 3) {
            Text(HerName.of(relationships))
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            if DiscreetMode.shared.isOn {
                // Discreet mode is on: her photos and videos are frosted.
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.leading, 2)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
        }
    }

    /// The pill's second line: the room and her mood, or Thoughtful in teal while his hard switch is on.
    @ViewBuilder
    func secondLine(_ room: Room?) -> some View {
        if talk.hardThoughtful {
            HStack(spacing: 3) {
                Image(systemName: "lightbulb.max.fill").font(.system(size: 10, weight: .semibold))
                Text(thoughtfulText).lineLimit(1)
            }
            .font(.system(size: 13))
            .foregroundStyle(.teal)
        } else if let room {
            Text(roomLine(room))
                .font(.system(size: 13))
                .foregroundStyle(Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255).opacity(0.6))
                .lineLimit(1)
        }
    }

    var thoughtfulText: String { cloud.ready ? "Thoughtful · Claude" : "Thoughtful" }

    /// "Bedroom · Cozy": a mood chip's short label when the mood is one of his chips, else the room alone
    /// (a long typed mood would crowd the pill).
    func roomLine(_ room: Room) -> String {
        let mood = Rooms.cleanMood(room.mood)
        guard !mood.isEmpty else { return room.name }
        if let chip = MoodChip.all.first(where: { $0.text == mood }) { return room.name + " · " + chip.label }
        return mood.count <= 14 ? room.name + " · " + mood : room.name
    }

    func pillLabel(_ room: Room?) -> String {
        let name = HerName.of(relationships)
        let roomPart = talk.hardThoughtful ? ", " + thoughtfulText.replacingOccurrences(of: " · ", with: ", ")
            : (room.map { ", " + roomLine($0).replacingOccurrences(of: " · ", with: ", ") } ?? "")
        let hidden = DiscreetMode.shared.isOn ? ". Photos hidden" : ""
        return name + roomPart + hidden + ". Opens her details."
    }
}

/// Liquid Glass on iOS 26, a material capsule before it.
/// Frosted glass behind a sheet, so the chat shows through blurred (his request).
struct GlassSheet: ViewModifier {
    func body(content: Content) -> some View {
        content
            // Dark frosted glass: the live chat shows through blurred, with only a faint hint of her
            // photo's color behind the header, like the contact card in Messages (his reference).
            .presentationBackground { HerGlowBackground() }
            .environment(\.colorScheme, .dark)
            .presentationCornerRadius(28)
            .presentationDragIndicator(.visible)
    }
}

/// Frosted glass with a glow taken from her photo's average color, strongest at the top.
struct HerGlowBackground: View {
    @Query private var relationships: [Relationship]
    @State private var tint: Color?
    @State private var poster: UIImage?

    private var fileName: String? { relationships.first?.lookRefs.first?.fileName }

    var body: some View {
        // Like the Contacts card (his reference): her own photo, hugely blurred, fills the sheet as
        // colored glass; it darkens toward the bottom so rows stay readable. Without a photo, frost
        // with a faint tint.
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if let poster {
                    Image(uiImage: poster)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: 70, opaque: true)
                        .saturation(1.3)
                        .clipped()
                    LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.42), .black.opacity(0.65)],
                                   startPoint: .top, endPoint: .bottom)
                    Rectangle().fill(.ultraThinMaterial).opacity(0.35)
                } else {
                    Rectangle().fill(.ultraThinMaterial)
                    Rectangle().fill(.black.opacity(0.18))
                    if let tint {
                        RadialGradient(colors: [tint.opacity(0.22), tint.opacity(0.06), .clear],
                                       center: .init(x: 0.5, y: 0.1), startRadius: 10, endRadius: 420)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
        .task(id: fileName) {
            guard let fileName else { tint = nil; poster = nil; return }
            let url = Storage.imagesDirectory.appending(path: fileName)
            // Small is enough under a 70-point blur, and keeps memory low.
            poster = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 160, height: 160))
            }.value
            let rgb = await Task.detached(priority: .utility) { Self.average(url) }.value
            tint = rgb.map { Color(red: $0.0, green: $0.1, blue: $0.2) }
        }
    }

    /// Her photo drawn into one pixel: its average color, a little brighter so the glow reads.
    nonisolated static func average(_ url: URL) -> (Double, Double, Double)? {
        guard let image = UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 24, height: 24)),
              let cg = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        func lift(_ v: UInt8) -> Double { min(1, Double(v) / 255 * 1.25 + 0.05) }
        return (lift(pixel[0]), lift(pixel[1]), lift(pixel[2]))
    }
}

/// Glass behind a rounded control (the text box), as in Messages.
struct GlassField: ViewModifier {
    var cornerRadius: CGFloat = 22

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        }
    }
}

/// With the chat's own back button (so the chevron shows alone), iOS turns off the edge swipe
/// back; this turns it on again for every navigation stack in the app.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}

/// Behind the chat's back chevron: the rooms, Messages-style. Tapping one sets the scene for the
/// conversation and her photos, then goes back to the chat. It is one conversation and one memory.
struct RoomListView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(AppNavigation.self) private var navigation
    @Query(sort: [SortDescriptor(\Room.order), SortDescriptor(\Room.createdAt)]) private var rooms: [Room]

    var body: some View {
        List {
            Button { pick(nil) } label: {
                RoomListRow(title: "No room", subtitle: "Wherever your message says", photo: nil,
                            picked: chat.selectedRoomID == nil, systemImage: "bubble.left.and.bubble.right")
            }
            ForEach(rooms) { room in
                Button { pick(room.id) } label: {
                    RoomListRow(title: room.name, subtitle: subtitle(room), photo: room.photos.first,
                                picked: chat.selectedRoomID == room.id, systemImage: "house")
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Rooms")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { RoomsView() } label: { Text("Edit") }
            }
        }
        .onAppear { ChatController.seedRoomsIfNeeded(context: context) }
    }

    private func subtitle(_ room: Room) -> String {
        let mood = room.mood.trimmingCharacters(in: .whitespacesAndNewlines)
        if !mood.isEmpty { return mood }
        return room.photos.isEmpty ? "No photos yet" : "\(room.photos.count) photo\(room.photos.count == 1 ? "" : "s")"
    }

    private func pick(_ id: UUID?) {
        chat.selectedRoomID = id
        navigation.path = [.chat]
    }
}

private struct RoomListRow: View {
    let title: String
    let subtitle: String
    let photo: String?
    let picked: Bool
    let systemImage: String
    @State private var image: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    LinearGradient(colors: [Color(white: 0.5), Color(white: 0.32)], startPoint: .top, endPoint: .bottom)
                    Image(systemName: systemImage).font(.title3).foregroundStyle(.white)
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            if picked {
                Image(systemName: "checkmark").font(.body.bold()).foregroundStyle(Theme.accentTint)
                    .accessibilityLabel("Current room")
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .task(id: photo) {
            guard let photo else { image = nil; return }
            let url = ChatController.roomPhotoURL(photo)
            image = await Task.detached(priority: .userInitiated) {
                UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 156, height: 156))
            }.value
        }
    }
}

/// Behind her name, like a Messages contact page: who she is, then everything already made.
/// Browsing here never loads a model; new things start from the + by the text box.
/// Her details, laid out like a contact in Messages: her large photo and name, round glass actions
/// (Ask for a photo, Studio, After Dark, Comic, Mood), then a row of tab pills over rounded cards. It opens as
/// a frosted glass sheet over the chat; each card opens the screen it names.
struct HerDetailsView: View {
    @Environment(ChatController.self) private var chat
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var relationships: [Relationship]
    @Query(sort: [SortDescriptor(\Room.order), SortDescriptor(\Room.createdAt)]) private var rooms: [Room]
    /// True when shown as the glass sheet (Done closes it); false when pushed (Back).
    var inSheet = false
    @State private var editing = false
    @State private var moodRoom: Room?
    @State private var openPlace: HerInfoCards.Place?
    @State private var finding = false

    private var herName: String { HerName.of(relationships) }
    private var currentRoom: Room? { PickedRoom.of(rooms, id: chat.selectedRoomID) }

    var body: some View {
        List {
            Section {
                header
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            // Find (review 2, N8): looks like a search field; opens one search over everything.
            Section {
                Button { finding = true } label: {
                    Label("Find messages, photos, stories…", systemImage: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Find")
                .listRowBackground(inSheet ? Rectangle().fill(.black.opacity(0.34)) : nil)
            }
            HerInfoCards(jump: jump, open: $openPlace)
                // Dark glass cards over her blurred photo: a light photo made white-tinted cards too pale
                // for red and white text (his note), so the rows get a darker backing.
                .listRowBackground(inSheet ? Rectangle().fill(.black.opacity(0.34)) : nil)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .scrollContentBackground(inSheet ? .hidden : .automatic)
        .modifier(ClearNavigationBackground(on: inSheet))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: { Image(systemName: inSheet ? "xmark" : "chevron.left") }
                    .accessibilityLabel(inSheet ? "Close" : "Back")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editing = true }
            }
        }
        .navigationDestination(isPresented: $editing) { PersonaEditor() }
        .navigationDestination(item: $openPlace) { place in
            HerInfoCards.destination(place, herName: herName, jump: jump)
        }
        .sheet(item: $moodRoom) { room in RoomMoodSheet(room: room) }
        .sheet(isPresented: $finding) { FindView(herName: herName) }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HerAvatar(size: 112)
            Text(herName).font(.title.bold())
            // The room and its mood, one tap to change the mood (as in his approved mockup).
            if let room = currentRoom {
                Button { moodRoom = room } label: {
                    let mood = Rooms.cleanMood(room.mood)
                    HStack(spacing: 4) {
                        Text(mood.isEmpty ? room.name : "\(room.name) · \(mood)").lineLimit(1)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(room.name). Change the mood.")
            }
            HStack(spacing: 10) {
                action("Photo", symbol: "camera.fill") { close(then: .askPhoto) }
                Menu {
                    Button("Voice call", systemImage: "phone") { close(then: .voiceCall) }
                    Button("Video call", systemImage: "video") { close(then: .videoCall) }
                } label: { actionFace("Call", symbol: "phone.fill") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Call her")
                if let room = currentRoom {
                    action("Mood", symbol: "theatermasks.fill") { moodRoom = room }
                }
                action("After Dark", symbol: "moon.stars.fill") { close(then: .story) }
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    /// A glass tile with a short label, four across like the Contacts card's buttons.
    private func action(_ title: String, symbol: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { actionFace(title, symbol: symbol) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
    }

    private func actionFace(_ title: String, symbol: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
            Text(title)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, minHeight: 58)
        .modifier(GlassField(cornerRadius: 16))
        .contentShape(.rect(cornerRadius: 16))
    }

    /// Closes the sheet (or goes back) and has the chat do the action.
    private func close(then action: AppNavigation.DetailsAction) {
        navigation.detailsAction = action
        if inSheet { navigation.showingDetails = false } else { dismiss() }
    }

    private func jump(_ id: UUID?) {
        navigation.showInChat(id)
        if !inSheet { dismiss() }
    }

}

/// Lets the sheet's frosted background show through the navigation stack (iOS 18+).
struct ClearNavigationBackground: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on, #available(iOS 18.0, *) {
            content.containerBackground(.clear, for: .navigation)
        } else {
            content
        }
    }
}

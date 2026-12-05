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

    /// Back to the chat (closing her details page and anything opened from it), scrolled to `id`.
    func showInChat(_ id: UUID?) {
        jumpTo = id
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

/// The chat's title: her picture and name, centered. Tapping opens her details page.
struct ChatTitle: View {
    @Environment(AppNavigation.self) private var navigation
    @Query private var relationships: [Relationship]

    var body: some View {
        Button { navigation.path.append(.details) } label: {
            HerAvatar(size: 40)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(HerName.of(relationships) + ". Opens her details.")
    }
}

/// Under her picture, Messages-style: her name with a chevron in a rounded glass pill, and the room
/// he picked on a second line. Tapping it opens her details page. The chat scrolls under it.
struct ChatNamePill: View {
    @Environment(AppNavigation.self) private var navigation
    @Environment(ChatController.self) private var chat
    @Environment(\.modelContext) private var context
    @State private var editingMood: Room?
    @Query private var relationships: [Relationship]
    @Query(sort: [SortDescriptor(\Room.order), SortDescriptor(\Room.createdAt)]) private var rooms: [Room]

    var body: some View {
        let room = PickedRoom.of(rooms, id: chat.selectedRoomID)
        // Messages-style header: her photo, then a name card (bold name with a chevron, the room
        // under it) in rounded glass. The whole strip across the top is the button (his request: a wide target, so a tap
        // near the card never falls through to a photo underneath).
        Button { navigation.path.append(.details) } label: {
          // Her large photo, centered, with the name card overlapping its bottom edge (as in Messages).
          VStack(spacing: -14) {
            HerAvatar(size: 76)
            VStack(spacing: 2) {
                HStack(spacing: 5) {
                    Text(HerName.of(relationships))
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
                if let room {
                    Text(room.name)
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 9)
            .frame(minWidth: 160)
            .modifier(PillBackground())
          }
            .padding(.top, 2)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Long-press: set the current room's mood in one tap, or open the mood sheet.
        .contextMenu {
            if let room {
                Section("Mood in the \(room.name.lowercased())") {
                    ForEach(MoodChip.all) { chip in
                        Button(chip.label, systemImage: Rooms.cleanMood(room.mood) == chip.text ? "checkmark" : "circle") {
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
        .accessibilityLabel(HerName.of(relationships) + (room.map { ", " + $0.name } ?? "") + ". Opens her details.")
        .accessibilityHint("Touch and hold to set the room's mood.")
    }
}

/// Liquid Glass on iOS 26, a material capsule before it.
private struct PillBackground: ViewModifier {
    private let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

    func body(content: Content) -> some View {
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
                Image(systemName: "checkmark").font(.body.bold()).foregroundStyle(.pink)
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
/// Her details, laid out like a contact in Messages: a round back button, Edit (her persona) top
/// right, her large avatar and name, then a row of tabs over rounded cards. Each card opens the
/// screen it names.
struct HerDetailsView: View {
    @Environment(ChatController.self) private var chat
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @Query private var relationships: [Relationship]
    @Query(sort: [SortDescriptor(\Room.order), SortDescriptor(\Room.createdAt)]) private var rooms: [Room]
    @State private var tab: DetailsTab = .info
    @State private var editing = false
    private let eroticLiterature = FeatureFlags.eroticLiteratureOn

    enum DetailsTab: String, CaseIterable, Identifiable {
        case info = "Info", photos = "Photos", found = "Found", made = "Made", rooms = "Rooms"
        var id: String { rawValue }
    }

    private var herName: String { HerName.of(relationships) }

    var body: some View {
        VStack(spacing: 0) {
            header
            tabRow
            List { cards }
                .listStyle(.insetGrouped)
                .listSectionSpacing(14)
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Back")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editing = true }
            }
        }
        .navigationDestination(isPresented: $editing) { PersonaEditor() }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HerAvatar(size: 96)
            Text(herName).font(.title2.bold())
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 10)
    }

    private var tabRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(DetailsTab.allCases) { item in
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { tab = item }
                    } label: {
                        Text(item.rawValue)
                            .font(.body.weight(tab == item ? .semibold : .regular))
                            .foregroundStyle(tab == item ? Color.primary : Color.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background {
                                if tab == item { Capsule().fill(Color(.tertiarySystemFill)) }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 6)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder private var cards: some View {
        switch tab {
        case .info:
            Section {
                NavigationLink { PersonaEditor() } label: { Label("Persona", systemImage: "person.text.rectangle") }
            }
            Section {
                NavigationLink { MemoryView() } label: { Label("Memory", systemImage: "brain") }
            }
            Section {
                NavigationLink { JobsView() } label: { jobsLabel }
            }
        case .photos:
            Section {
                NavigationLink {
                    ChatGalleryView(showsDone: false) { id in navigation.showInChat(id) }
                } label: { Label("Her photos", systemImage: "photo.on.rectangle") }
            }
            Section {
                NavigationLink { CaptionedPhotosView(shelf: .stills) } label: { Label("Captioned", systemImage: "text.below.photo") }
                NavigationLink { CaptionedPhotosView(shelf: .gifs) } label: { Label("GIFs", systemImage: "square.stack.3d.forward.dottedline") }
            }
        case .found:
            Section {
                NavigationLink {
                    FoundGalleryView(herName: herName, onShared: { navigation.showInChat(nil) }, showsDone: false)
                } label: { Label("Found", systemImage: "tray.and.arrow.down") }
            }
        case .made:
            Section {
                NavigationLink { ComicsListView() } label: { Label("Comics", systemImage: "rectangle.split.2x2") }
            }
            if eroticLiterature {
                Section {
                    NavigationLink { LiteratureLibraryView() } label: { Label("Stories", systemImage: "text.book.closed") }
                }
            }
        case .rooms:
            Section {
                if let room = PickedRoom.of(rooms, id: chat.selectedRoomID) {
                    LabeledContent("Current room", value: room.name)
                }
                NavigationLink { RoomsView() } label: { Label("Rooms", systemImage: "house") }
            }
        }
    }

    /// Jobs, with the running job's line under it while one runs or waits.
    private var jobsLabel: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Jobs")
                    if !JobCenter.shared.board.queue.isEmpty, let line = JobCenter.shared.board.capsuleLine {
                        Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            } icon: {
                Image(systemName: "paintbrush.pointed")
            }
        }
    }
}

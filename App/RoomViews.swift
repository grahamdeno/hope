import SwiftUI
import SwiftData
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import HopeCore

/// Settings > Rooms: rooms in his house, each with up to five photos, so her photos can be set in
/// those real spaces. Photos stay inside Hope (complete file protection) and are never saved to Photos.
struct RoomsView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Query(sort: [SortDescriptor(\Room.order), SortDescriptor(\Room.createdAt)]) private var rooms: [Room]
    @State private var adding = false
    @State private var newName = ""

    var body: some View {
        Form {
            Section {
                ForEach(rooms) { room in
                    NavigationLink { RoomDetailView(room: room) } label: { RoomRow(room: room) }
                }
                .onDelete { offsets in
                    for i in offsets { chat.deleteRoom(rooms[i], context: context) }
                }
                Button {
                    newName = ""
                    adding = true
                } label: {
                    Label("Add space", systemImage: "plus")
                }
            } footer: {
                Text("Name a room in your message (\"a pic in the kitchen\") or pick one in the chat, and her photo is set there: the room's photo is the starting point, so the room stays and she's in it. Photos stay inside Hope and are never saved to Photos. Use photos of the room only, with no people in them.")
            }
        }
        .navigationTitle("Rooms")
        .onAppear { ChatController.seedRoomsIfNeeded(context: context) }
        .alert("Add space", isPresented: $adding) {
            TextField("Name", text: $newName)
            Button("Add") { chat.addRoom(named: newName, context: context) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("For example Office, Bathroom or Balcony.")
        }
    }
}

private struct RoomRow: View {
    let room: Room

    var body: some View {
        HStack(spacing: 12) {
            if let first = room.photos.first, let image = UIImage(contentsOfFile: ChatController.roomPhotoURL(first).path) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 8))
            } else {
                RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.2))
                    .frame(width: 44, height: 44)
                    .overlay(Image(systemName: "house").foregroundStyle(.secondary))
            }
            VStack(alignment: .leading) {
                Text(room.name)
                Text(room.photos.isEmpty ? "No photos yet" : "\(room.photos.count) photo\(room.photos.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct RoomDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    let room: Room

    @State private var name = ""
    @State private var items: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var pending: [Data] = []
    @State private var confirmEmpty = false
    @State private var confirmDelete = false
    @State private var status: String?
    @State private var checking = false

    private var space: Int { max(0, Rooms.maxPhotos - room.photos.count) }

    var body: some View {
        Form {
            Section("Name") {
                TextField("Name", text: $name)
                    .onSubmit { chat.renameRoom(room, to: name, context: context) }
            }
            Section {
                if !room.photos.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                        ForEach(room.photos, id: \.self) { photo in
                            RoomPhotoThumb(name: photo) {
                                chat.removeRoomPhoto(photo, from: room, context: context)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                if space > 0 {
                    HStack(spacing: 16) {
                        PhotosPicker(selection: $items, maxSelectionCount: space, matching: .images) {
                            Label("Photos", systemImage: "photo.on.rectangle")
                        }
                        Button { importing = true } label: { Label("Files", systemImage: "folder") }
                        ClipboardImageButton(iconOnly: true) { data in pending = [data]; confirmEmpty = true }
                    }
                    .buttonStyle(.borderless)
                }
                if checking { ProgressView("Checking the photos…").font(.footnote) }
                if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text("Photos (\(room.photos.count) of \(Rooms.maxPhotos))")
            } footer: {
                Text(footer)
            }
            Section {
                Button("Delete room", role: .destructive) { confirmDelete = true }
            }
        }
        .navigationTitle(room.name)
        .onAppear { name = room.name }
        .onDisappear { chat.renameRoom(room, to: name, context: context) }
        .onChange(of: items) {
            guard !items.isEmpty else { return }
            let picked = items
            Task {
                var loaded: [Data] = []
                for item in picked {
                    if let data = try? await item.loadTransferable(type: Data.self) { loaded.append(data) }
                }
                items = []
                if !loaded.isEmpty { pending = loaded; confirmEmpty = true }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            var loaded: [Data] = []
            for url in urls.prefix(space) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) { loaded.append(data) }
            }
            if !loaded.isEmpty { pending = loaded; confirmEmpty = true }
        }
        .confirmationDialog(pending.count > 1 ? "Add these \(pending.count) photos of the room?" : "Add this photo of the room?",
                            isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button(pending.count > 1 ? "Yes, they show the room only, no people" : "Yes, it shows the room only, no people") { save() }
            Button("Cancel", role: .cancel) { pending = [] }
        } message: {
            Text("Only the room, with nobody in it. The photos stay inside Hope and are never saved to Photos.")
        }
        .confirmationDialog("Delete \(room.name) and its photos?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete room", role: .destructive) {
                chat.deleteRoom(room, context: context)
                dismiss()
            }
        }
    }

    private var footer: String {
        var parts = ["The photo is the starting point for her photo, so the room stays as it is and she's added in."]
        if !modelStore.imageSpec.supportsReference {
            parts.append("The current photo model can't start from a photo; it uses the room's name only.")
        }
        if modelStore.visionState == .ready {
            parts.append("New photos are checked, and any with a person in them are removed.")
        }
        return parts.joined(separator: " ")
    }

    private func save() {
        let batch = pending
        pending = []
        let before = Set(room.photos)
        var problem: String?
        for data in batch {
            do { try chat.addRoomPhoto(data, to: room, context: context) } catch { problem = error.localizedDescription }
        }
        let added = room.photos.filter { !before.contains($0) }
        status = problem
        guard !added.isEmpty, modelStore.visionState == .ready else { return }
        checking = true
        Task {
            let removed = await chat.checkRoomPhotos(added, in: room, context: context, modelStore: modelStore)
            checking = false
            if let removed, removed > 0 {
                status = "Removed \(removed) photo\(removed == 1 ? "" : "s") with people in it. Use photos of the room only."
            } else if removed == nil {
                status = "Couldn't check the photos right now."
            }
        }
    }
}

private struct RoomPhotoThumb: View {
    let name: String
    let onRemove: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let image = UIImage(contentsOfFile: ChatController.roomPhotoURL(name).path) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(minWidth: 96, maxWidth: .infinity, minHeight: 96, maxHeight: 96)
                    .clipShape(.rect(cornerRadius: 10))
            }
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill").font(.title3)
                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
            }
            .buttonStyle(.plain)
            .padding(4)
            .accessibilityLabel("Remove photo")
        }
    }
}

/// The chat's room picker: where her next photos are set. "Any" means the room his message names.
struct RoomPicker: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Query(sort: [SortDescriptor(\Room.order), SortDescriptor(\Room.createdAt)]) private var rooms: [Room]

    var body: some View {
        @Bindable var chat = chat
        Menu {
            Picker("Room for her photos", selection: $chat.selectedRoomID) {
                Text("From my message").tag(UUID?.none)
                ForEach(rooms) { room in
                    Text(room.name).tag(UUID?.some(room.id))
                }
            }
        } label: {
            Image(systemName: chat.selectedRoomID == nil ? "house" : "house.fill")
        }
        .accessibilityLabel("Room for her photos")
        .onAppear { ChatController.seedRoomsIfNeeded(context: context) }
    }
}

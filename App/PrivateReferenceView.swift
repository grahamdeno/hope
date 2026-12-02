import SwiftUI
import SwiftData
import PhotosUI
import LocalAuthentication
import HopeCore

/// Settings > Model > Intimate reference. Locked behind Face ID (or the passcode) every time it's
/// opened. Photos here stay in Hope's protected folder on this phone, are never shown anywhere else,
/// and guide a photo only when his request calls for that tag (a body part, a close-up of her face,
/// or a full-body ask).
struct PrivateReferenceView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Environment(\.scenePhase) private var scenePhase
    @Query private var relationships: [Relationship]
    @State private var unlocked = false
    @State private var failed = false
    @State private var items: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var pending: [Data] = []
    @State private var pendingTag = "face"
    @State private var confirmAdult = false
    @State private var status: String?

    private var refs: [PrivateRef] { relationships.first?.privateRefs ?? [] }
    private var tags: [String] { PrivateRef.tags + ChatController.extraDetailWords.filter { !PrivateRef.tags.contains($0.lowercased()) } }

    var body: some View {
        Group {
            if unlocked {
                list
            } else {
                ContentUnavailableView {
                    Label("Locked", systemImage: "lock.fill")
                } description: {
                    Text(failed ? "Couldn't unlock." : "Unlock with Face ID to see these photos.")
                } actions: {
                    Button("Unlock") { authenticate() }
                }
            }
        }
        .navigationTitle("Intimate reference")
        .onAppear { authenticate() }
        // Locks again only when Hope goes to the background. Not when it's merely inactive: the photo
        // picker's own Face ID for the Hidden album makes Hope inactive for a moment, and locking then
        // closed the picker before he could choose (build 14: "the double face lock").
        .onChange(of: scenePhase) { if scenePhase == .background { unlocked = false } }
    }

    private var list: some View {
        Form {
            Section {
                ForEach(refs) { ref in
                    HStack(spacing: 12) {
                        if let image = UIImage(contentsOfFile: ChatController.roomPhotoURL(ref.fileName).path) {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 10))
                        }
                        Menu {
                            ForEach(tags, id: \.self) { tag in
                                Button(tag) { chat.retagPrivateRef(ref, tag: tag, context: context) }
                            }
                        } label: {
                            Text(ref.tag)
                        }
                        Spacer()
                        Button(role: .destructive) { chat.removePrivateRef(ref, context: context) } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove")
                    }
                }
            } footer: {
                Text(footer)
            }
            Section("Add") {
                Picker("Tag for new photos", selection: $pendingTag) {
                    ForEach(tags, id: \.self) { Text($0).tag($0) }
                }
                HStack(spacing: 16) {
                    PhotosPicker(selection: $items, maxSelectionCount: 10, matching: .images) {
                        Label("Photos", systemImage: "photo.on.rectangle")
                    }
                    Button { importing = true } label: { Label("Files", systemImage: "folder") }
                    ClipboardImageButton(iconOnly: true) { data in pending = [data]; confirmAdult = true }
                }
                .buttonStyle(.borderless)
                if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .onChange(of: items) {
            guard !items.isEmpty else { return }
            let picked = items
            Task {
                var loaded: [Data] = []
                for item in picked {
                    if let data = try? await item.loadTransferable(type: Data.self) { loaded.append(data) }
                }
                items = []
                if !loaded.isEmpty {
                    pending = loaded
                    confirmAdult = true
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            var loaded: [Data] = []
            for url in urls.prefix(20) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) { loaded.append(data) }
            }
            if !loaded.isEmpty {
                pending = loaded
                confirmAdult = true
            }
        }
        .confirmationDialog("Add \(pending.count == 1 ? "this photo" : "these \(pending.count) photos") as \"\(pendingTag)\"?",
                            isPresented: $confirmAdult, titleVisibility: .visible) {
            Button("Yes: everyone shown is an adult (18+) who agreed to this") { save() }
            Button("Cancel", role: .cancel) { pending = [] }
        } message: {
            Text("Only photos of adults who agreed to their use here. They stay inside Hope on this phone, locked behind Face ID, and are never saved to Photos or shared.")
        }
    }

    private var footer: String {
        var text = "Used only when a request calls for it: a photo of a body part uses one tagged with that part, a close-up of her face uses \"face\", and an explicit full-body request uses \"full body\". Otherwise photos use her written look and seed."
        if !modelStore.canUseReference {
            text += " The current photo model can't start from a photo, so these aren't used with it."
        }
        return text
    }

    private func save() {
        var added = 0
        for data in pending {
            if (try? chat.addPrivateRef(data, tag: pendingTag, context: context)) != nil { added += 1 }
        }
        status = added == pending.count ? nil : "\(pending.count - added) photo(s) couldn't be read."
        pending = []
    }

    private func authenticate() {
        guard !unlocked else { return }
        let laContext = LAContext()
        var error: NSError?
        guard laContext.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            failed = true
            return
        }
        laContext.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Show the intimate reference photos") { success, _ in
            Task { @MainActor in
                unlocked = success
                failed = !success
            }
        }
    }
}

import SwiftUI
import SwiftData
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import HopeCore

/// "Her look from a photo": several reference photos from Photos (multi-select), Files or the clipboard,
/// each tagged by framing. They are kept inside the app only; for each photo she sends, the one whose
/// framing matches the request is the starting image.
struct LookReferenceSection: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Query private var relationships: [Relationship]
    /// Called with the look the vision model wrote, so an open editor shows it.
    var onAppearance: (String) -> Void = { _ in }

    @State private var items: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var pending: [Data] = []
    @State private var confirmAdult = false
    @State private var status: String?
    @State private var describing = false

    private var relationship: Relationship? { relationships.first }
    private var refs: [LookRef] { relationship?.lookRefs ?? [] }
    private var room: Int { max(0, LookReference.maxReferences - refs.count) }
    private var visionReady: Bool { modelStore.visionState == .ready }

    var body: some View {
        Section {
            ForEach(refs) { ref in
                LookRefRow(ref: ref, onTag: { framing in
                    chat.tagLookReference(ref.fileName, framing: framing, context: context)
                }, onRemove: {
                    chat.removeLookReference(ref.fileName, context: context)
                })
            }
            if !refs.isEmpty {
                VStack(alignment: .leading) {
                    Text("How close to her look")
                    Slider(value: closeness, in: 0...1) {
                        Text("How close to her look")
                    } minimumValueLabel: {
                        Text("Looser").font(.caption)
                    } maximumValueLabel: {
                        Text("Closer").font(.caption)
                    }
                }
                if visionReady {
                    Button(describing ? "Looking…" : "Write her look from these photos") { analyze() }
                        .disabled(describing || chat.isBusy)
                }
            }
            if room > 0 {
                HStack(spacing: 16) {
                    PhotosPicker(selection: $items, maxSelectionCount: room, matching: .images) {
                        Label("Photos", systemImage: "photo.on.rectangle")
                    }
                    Button { importing = true } label: {
                        Label("Files", systemImage: "folder")
                    }
                    ClipboardImageButton(iconOnly: true) { data in pending = [data]; confirmAdult = true }
                }
                .buttonStyle(.borderless)
            }
            if let status {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Her look from photos")
        } footer: {
            Text(footer)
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
            for url in urls.prefix(room) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) { loaded.append(data) }
            }
            if !loaded.isEmpty {
                pending = loaded
                confirmAdult = true
            }
        }
        .confirmationDialog(pending.count > 1 ? "Use these \(pending.count) photos for her look?" : "Use this photo for her look?",
                            isPresented: $confirmAdult, titleVisibility: .visible) {
            Button(pending.count > 1 ? "Yes, they're all photos of an adult (18+)" : "Yes, it's a photo of an adult (18+)") { save() }
            Button("Cancel", role: .cancel) { pending = [] }
        } message: {
            Text("Only use photos of an adult. They stay inside Hope and are never saved back to Photos.")
        }
    }

    private var footer: String {
        var parts = ["Up to \(LookReference.maxReferences) photos. For each photo she sends, the one tagged with the same framing (close-up, waist up or full body) is the starting point; if none matches, her written look and saved seed are used."]
        if !modelStore.imageSpec.supportsReference {
            parts.append("The SDXL photo model can't start from a photo, so it uses her written look only; switch to Standard in Model to use these.")
        }
        if visionReady {
            parts.append("New photos are tagged and her written look is filled in from all of them; you can change either.")
        } else {
            parts.append("Tag each photo and write her look by hand, or download \"Seeing your photos\" in Model to have both done for you.")
        }
        return parts.joined(separator: " ")
    }

    private var closeness: Binding<Double> {
        Binding(
            get: { relationship?.lookCloseness ?? LookReference.defaultCloseness },
            set: { value in
                relationship?.lookCloseness = value
                try? context.save()
            }
        )
    }

    private func save() {
        let batch = pending
        pending = []
        var added = 0
        var problem: String?
        for data in batch {
            do {
                try chat.addLookReference(data, context: context)
                added += 1
            } catch {
                problem = error.localizedDescription
            }
        }
        status = problem.map { added > 0 ? "Added \(added). \($0)" : $0 }
        if added > 0 && visionReady { analyze() }
    }

    private func analyze() {
        describing = true
        status = "Looking at the photos…"
        Task {
            let result = await chat.analyzeLook(context: context, modelStore: modelStore)
            describing = false
            switch result {
            case .done(let look, let tagged):
                if let look { onAppearance(look) }
                var parts: [String] = []
                if tagged > 0 { parts.append("Tagged \(tagged) photo\(tagged == 1 ? "" : "s").") }
                if look != nil { parts.append("Her look was written from the photos. Edit it above if you like.") }
                status = parts.isEmpty ? nil : parts.joined(separator: " ")
            case .refused(let removed):
                status = "Removed \(removed) photo\(removed == 1 ? "" : "s"). Only photos of adults can be used."
            case .failed(let message):
                status = message
            }
        }
    }
}

/// One reference: thumbnail, its framing tag (changeable by hand) and remove.
private struct LookRefRow: View {
    let ref: LookRef
    let onTag: (ImagePrompt.Framing?) -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let image = UIImage(contentsOfFile: ChatController.lookRefURL(ref).path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 64, height: 64)
                    .clipShape(.rect(cornerRadius: 10))
            } else {
                RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.2)).frame(width: 64, height: 64)
            }
            Menu {
                ForEach(ImagePrompt.Framing.allCases, id: \.self) { framing in
                    Button(framing.label) { onTag(framing) }
                }
                Button("Untagged") { onTag(nil) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ref.framing?.label ?? "Tag framing…")
                    if ref.taggedByVision {
                        Text("Tagged from the photo").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "trash")
            }
            .accessibilityLabel("Remove photo")
        }
        .buttonStyle(.borderless)
    }
}

/// Offered once, after her first photo.
struct LookReferenceOffer: View {
    @Environment(\.modelContext) private var context
    @State private var showSheet = false

    var body: some View {
        HStack {
            Text("Want her photos to start from a look you choose?")
                .font(.footnote)
            Spacer()
            Button("Choose") { showSheet = true }
                .font(.footnote.bold())
            Button {
                Relationship.current(in: context).lookReferenceOffered = true
                try? context.save()
            } label: {
                Image(systemName: "xmark").font(.footnote)
            }
            .accessibilityLabel("Not now")
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(Color(white: 0.12))
        .sheet(isPresented: $showSheet) {
            NavigationStack {
                Form { LookReferenceSection() }
                    .navigationTitle("Her look")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showSheet = false } }
                    }
            }
        }
    }
}

import SwiftUI
import SwiftData
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import HopeCore

/// "Her look from a photo": pick a reference from Photos, Files or the clipboard. It is kept inside the
/// app only and used as the starting image for every photo she sends.
struct LookReferenceSection: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Environment(ModelStore.self) private var modelStore
    @Query private var relationships: [Relationship]
    /// Called with the look the vision model wrote, so an open editor shows it.
    var onAppearance: (String) -> Void = { _ in }

    @State private var item: PhotosPickerItem?
    @State private var importing = false
    @State private var pending: Data?
    @State private var confirmAdult = false
    @State private var status: String?
    @State private var describing = false

    private var relationship: Relationship? { relationships.first }

    var body: some View {
        Section {
            if let relationship, let url = ChatController.lookReferenceURL(relationship),
               let image = UIImage(contentsOfFile: url.path) {
                HStack {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 96, height: 96)
                        .clipShape(.rect(cornerRadius: 12))
                    Spacer()
                    Button("Remove", role: .destructive) { chat.removeLookReference(context: context) }
                }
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
                if modelStore.visionState == .ready {
                    Button(describing ? "Looking…" : "Write her look from this photo") { describe() }
                        .disabled(describing || chat.isBusy)
                }
            }
            HStack(spacing: 16) {
                PhotosPicker(selection: $item, matching: .images) {
                    Label("Photos", systemImage: "photo.on.rectangle")
                }
                Button { importing = true } label: {
                    Label("Files", systemImage: "folder")
                }
                PasteButton(supportedContentTypes: [.image]) { providers in
                    guard let provider = providers.first else { return }
                    _ = provider.loadDataRepresentation(for: .image) { data, _ in
                        Task { @MainActor in
                            if let data { pending = data; confirmAdult = true }
                        }
                    }
                }
                .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            if let status {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Her look from a photo")
        } footer: {
            Text(footer)
        }
        .onChange(of: item) {
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    pending = data
                    confirmAdult = true
                }
                self.item = nil
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) {
                pending = data
                confirmAdult = true
            }
        }
        .confirmationDialog("Use this photo for her look?", isPresented: $confirmAdult, titleVisibility: .visible) {
            Button("Yes, it's a photo of an adult (18+)") { save() }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text("Only use a photo of an adult. It stays inside Hope and is never saved back to Photos.")
        }
    }

    private var footer: String {
        var parts = ["Every photo she sends starts from this one, with her saved look seed."]
        if !modelStore.imageSpec.supportsReference {
            parts.append("The SDXL photo model can't start from a photo, so it uses her written look only; switch to Standard in Model to use this.")
        }
        if modelStore.visionState == .ready {
            parts.append("Her written look is filled in from the photo; you can edit it.")
        } else {
            parts.append("Write her look by hand, or download \"Seeing your photos\" in Model to have it filled in from the photo.")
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
        guard let data = pending else { return }
        pending = nil
        do {
            try chat.setLookReference(data, context: context)
            status = nil
            if modelStore.visionState == .ready { describe() }
        } catch {
            status = "That photo could not be used."
        }
    }

    private func describe() {
        describing = true
        status = "Looking at the photo…"
        Task {
            let result = await chat.describeLook(context: context, modelStore: modelStore)
            describing = false
            switch result {
            case .written(let look):
                onAppearance(look)
                status = "Her look was written from the photo. Edit it above if you like."
            case .refused:
                status = "That photo can't be used. Only photos of adults."
            case .failed(let message):
                status = message
            }
        }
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

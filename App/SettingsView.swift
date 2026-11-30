import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import HopeCore

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Environment(ModelStore.self) private var modelStore

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    NavigationLink("Persona") { PersonaEditor() }
                    NavigationLink("Memory") { MemoryView() }
                    NavigationLink {
                        ModelSettingsView()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Model")
                            if let progress = modelStore.defaultImageProgress {
                                // The background photo-model download, visible without opening the page.
                                Text("Getting the photo model: \(progress.formatted(.percent.precision(.fractionLength(0))))")
                                    .font(.caption).foregroundStyle(.secondary)
                                ProgressView(value: progress)
                            }
                        }
                    }
                    NavigationLink("Rooms") { RoomsView() }
                }
                Section("Temperature") {
                    VStack(alignment: .leading) {
                        Slider(value: $settings.temperature, in: 0.1...1.5, step: 0.05)
                        Text(String(format: "%.2f (starts at 0.80)", settings.temperature))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Toggle("Face ID lock", isOn: $settings.faceIDLock)
                } footer: {
                    Text("Hope makes no network calls once the model is checked. It never sends notifications.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

struct PersonaEditor: View {
    @Environment(\.modelContext) private var context
    @State private var profile = PersonaProfile()
    @State private var loaded = false

    private let labels: [(PersonaProfile.Field, String)] = [
        (.herName, "Her name"),
        (.appearance, "Her look (used for every photo)"),
        (.personality, "Her personality"),
        (.howSheTalks, "How she talks"),
        (.sharedHistory, "Your shared history"),
        (.inJokes, "In-jokes"),
        (.hisLikes, "Your likes"),
        (.hisLimits, "Your limits"),
        (.explicitness, "How explicit she gets"),
    ]

    var body: some View {
        Form {
            ForEach(labels, id: \.0) { field, label in
                Section(label) {
                    TextField(label, text: binding(field), axis: .vertical)
                        .lineLimit(1...10)
                }
                if field == .appearance {
                    LookReferenceSection { look in profile.appearance = look }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button("Reset her photo look") {
                Relationship.current(in: context).lookSeed = nil
                try? context.save()
            }
            .font(.footnote)
            .padding(.bottom, 8)
        }
        .navigationTitle("Persona")
        .onAppear {
            guard !loaded else { return }
            profile = Relationship.current(in: context).profile
            loaded = true
        }
        .onDisappear {
            let relationship = Relationship.current(in: context)
            relationship.profile = profile
            try? context.save()
        }
    }

    private func binding(_ field: PersonaProfile.Field) -> Binding<String> {
        Binding(get: { profile[field] }, set: { profile[field] = $0 })
    }
}

struct MemoryView: View {
    @Environment(\.modelContext) private var context
    @Environment(ChatController.self) private var chat
    @Query(sort: \RememberedFact.createdAt) private var facts: [RememberedFact]
    @Query private var relationships: [Relationship]
    @State private var confirmClear = false
    @State private var newFact = ""

    var body: some View {
        Form {
            Section("She remembers") {
                ForEach(facts) { fact in
                    FactRow(fact: fact)
                }
                .onDelete { offsets in
                    for index in offsets { context.delete(facts[index]) }
                    try? context.save()
                }
                HStack {
                    TextField("Add something", text: $newFact)
                    Button("Add") {
                        let text = newFact.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return }
                        context.insert(RememberedFact(text: text))
                        try? context.save()
                        newFact = ""
                    }
                }
            }
            if let relationship = relationships.first {
                Section {
                    SummaryEditor(relationship: relationship)
                } header: {
                    Text("Summary")
                } footer: {
                    Text("She rewrites this after every 20 turns.")
                }
            }
            Section {
                Button("Clear everything", role: .destructive) { confirmClear = true }
            } footer: {
                Text("Deletes every message, everything she remembers and the summary. Her persona stays.")
            }
        }
        .navigationTitle("Memory")
        .confirmationDialog("Clear every message and memory?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear everything", role: .destructive) { chat.clearEverything(context: context) }
        }
    }
}

private struct FactRow: View {
    @Environment(\.modelContext) private var context
    @Bindable var fact: RememberedFact
    var body: some View {
        TextField("Fact", text: $fact.text, axis: .vertical)
            .onSubmit { try? context.save() }
            .onDisappear { try? context.save() }
    }
}

private struct SummaryEditor: View {
    @Environment(\.modelContext) private var context
    @Bindable var relationship: Relationship
    var body: some View {
        TextField("No summary yet", text: $relationship.summary, axis: .vertical)
            .lineLimit(3...20)
            .onDisappear { try? context.save() }
    }
}

struct ModelSettingsView: View {
    @Environment(ModelStore.self) private var modelStore
    @AppStorage("loadedContextTokens") private var loadedContext = 0
    @State private var confirmReplace = false
    @State private var importing = false

    var body: some View {
        Form {
            Section("Chat model") {
                LabeledContent("State", value: stateText)
                if let installed = modelStore.installed {
                    LabeledContent("Model", value: installed.displayName)
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: installed.sizeBytes, countStyle: .file))
                    LabeledContent("Checked", value: installed.checkedAt.formatted(date: .abbreviated, time: .shortened))
                }
                LabeledContent("This phone gets", value: modelStore.recommended.displayName)
                if loadedContext > 0 {
                    LabeledContent("Context", value: "\(loadedContext) tokens")
                }
                if let progress = modelStore.upgradeProgress {
                    LabeledContent("Switching to the smaller file", value: progress.formatted(.percent.precision(.fractionLength(0))))
                }
            }
            Section {
                LabeledContent("State", value: text(for: modelStore.imageState))
                LabeledContent("Model", value: modelStore.imageSpec.displayName)
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: modelStore.imageSpec.sizeBytes, countStyle: .file))
                if modelStore.canUseSDXL {
                    Picker("Photo model", selection: imageKind) {
                        Text("Standard (SD 1.5)").tag(ImageModelSpec.Kind.sd15)
                        Text("SDXL (larger, slower)").tag(ImageModelSpec.Kind.sdxl)
                        Text("WAI-Illustrious (illustrated, 4.3 GB)").tag(ImageModelSpec.Kind.wai17)
                        if modelStore.imageKind == .privateModel || ModelStore.imageFilesPresent(ImageModelCatalog.privateModel) {
                            Text(modelStore.privateModelName ?? "Private model").tag(ImageModelSpec.Kind.privateModel)
                        }
                    }
                    .disabled(isImageBusy)
                }
                if let progress = modelStore.defaultImageProgress {
                    LabeledContent("Getting the photo model in the background", value: progress.formatted(.percent.precision(.fractionLength(0))))
                }
                if case .failed = modelStore.imageState {
                    Button("Try the photo download again") { modelStore.retryImage() }
                }
                NavigationLink("Photo prompts (this phone only)") { PhotoDebugView() }
                if let note = modelStore.imageFallbackNote {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
                if let old = modelStore.fallbackKind {
                    Text("\(ImageModelCatalog.spec(old).displayName) stays on the phone until the new model has made its first photo, in case it doesn't work here.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Photos")
            } footer: {
                Text("Switching downloads the other photo model once, then removes the old one; only one is ever loaded. Photos are rendered on this phone and stay inside Hope. WAI-Illustrious is under the Fair AI Public License 1.0-SD, which comes with the download.")
            }
            if modelStore.canUseSDXL {
                PrivateModelSection()
            }
            Section {
                LabeledContent("State", value: text(for: modelStore.visionState))
                LabeledContent("Model", value: modelStore.visionSpec.displayName)
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: modelStore.visionSpec.sizeBytes, countStyle: .file))
                switch modelStore.visionState {
                case .missing:
                    Button("Download") { modelStore.startVisionDownload() }
                case .failed:
                    Button("Try the download again") { modelStore.retryVision() }
                case .ready:
                    Button("Remove", role: .destructive) { modelStore.removeVision() }
                case .downloading, .checking:
                    EmptyView()
                }
            } header: {
                Text("Seeing your photos")
            } footer: {
                Text("Optional. Lets her look at photos you attach. The photo is described on this phone, then she replies. Your photos stay inside Hope and are never saved to Photos.")
            }
            Section {
                Button("Replace model", role: .destructive) { confirmReplace = true }
                Button("Import a model from Files") { importing = true }
            } footer: {
                Text("Replace deletes the model on this phone and shows the download screen again.")
            }
        }
        .navigationTitle("Model")
        .confirmationDialog("Delete the model and download it again?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Replace model", role: .destructive) {
                Task {
                    await LLMEngine.shared.unload()
                    modelStore.replace()
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { result in
            if case .success(let url) = result {
                Task {
                    await LLMEngine.shared.unload()
                    await modelStore.importFromFiles(url)
                }
            }
        }
    }

    private var imageKind: Binding<ImageModelSpec.Kind> {
        Binding(get: { modelStore.imageKind }, set: { kind in
            Task {
                await ImageEngine.shared.unload()
                modelStore.useImageModel(kind)
            }
        })
    }

    private var isImageBusy: Bool {
        switch modelStore.imageState {
        case .downloading, .checking: true
        default: false
        }
    }

    private func text(for state: ModelStore.State) -> String {
        switch state {
        case .ready: "Ready"
        case .missing: "Not installed"
        case .downloading(let f): "Downloading \(Int(f * 100))%"
        case .checking: "Checking"
        case .failed(let m): m
        }
    }

    private var stateText: String {
        switch modelStore.state {
        case .ready: "Ready"
        case .missing: "Not installed"
        case .downloading(let f): "Downloading \(Int(f * 100))%"
        case .checking: "Checking"
        case .failed(let m): m
        }
    }
}

/// His own private model from his private GitHub repository's latest release. The token is pasted
/// once and kept only in this phone's Keychain; it's used only to download the release files.
struct PrivateModelSection: View {
    @Environment(ModelStore.self) private var modelStore
    @State private var repo = ""
    @State private var token = ""
    @State private var saved = PrivateModelToken.isSaved
    @State private var saveFailed = false

    var body: some View {
        Section {
            TextField("owner/repository", text: $repo)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { modelStore.privateRepo = repo }
            if saved {
                LabeledContent("GitHub token", value: "Saved in Keychain")
                Button("Remove token", role: .destructive) {
                    PrivateModelToken.remove()
                    saved = false
                }
            } else {
                SecureField("Paste a fine-grained read-only token", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save token") {
                    saved = PrivateModelToken.save(token)
                    saveFailed = !saved
                    token = ""
                }
                .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if saveFailed { Text("Couldn't save the token.").font(.footnote).foregroundStyle(.red) }
            }
            switch modelStore.privateInstall {
            case .working(let what, let fraction):
                VStack(alignment: .leading, spacing: 6) {
                    Text(what).font(.footnote)
                    ProgressView(value: fraction)
                }
                Button("Stop", role: .destructive) { modelStore.cancelPrivateInstall() }
            case .failed(let why):
                Text(why).font(.footnote).foregroundStyle(.red)
                installButton(title: "Try again")
            case .installed:
                Text("Installed. Photos now use it.").font(.footnote)
            case nil:
                installButton(title: modelStore.imageKind == .privateModel ? "Check for a newer version" : "Download and use")
            }
        } header: {
            Text("Private model")
        } footer: {
            Text("Downloads the model from the latest release of your private GitHub repository (about 3 GB; keep Hope open), checks every file, and prepares it on this phone. The token stays in this phone's Keychain only and is used only for this download.")
        }
        .onAppear { repo = modelStore.privateRepo }
    }

    private func installButton(title: String) -> some View {
        Button(title) {
            modelStore.privateRepo = repo
            modelStore.installPrivateModel()
        }
        .disabled(!saved || !PrivateModelManifest.isValidRepo(repo.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
}

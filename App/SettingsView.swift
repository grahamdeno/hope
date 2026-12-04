import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import HopeCore

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Environment(ModelStore.self) private var modelStore

    var body: some View {
        NavigationStack {
            Form {
                Section("Her") {
                    NavigationLink("Persona") { PersonaEditor() }
                    NavigationLink("Memory") { MemoryView() }
                    NavigationLink("She writes first") { InitiativeSettingsView() }
                    NavigationLink("Rooms") { RoomsView() }
                }
                Section("What she makes") {
                    NavigationLink("Chat") { ChatSettingsView() }
                    NavigationLink("Photos") { PhotoSettingsView() }
                    NavigationLink("Studio") { StudioSettingsView() }
                }
                Section {
                    NavigationLink {
                        ModelSettingsView()
                    } label: {
                        ModelsRowLabel()
                    }
                }
                Section("Phone and privacy") {
                    NavigationLink("Jobs") { JobsView() }
                    NavigationLink("Storage") { StorageView() }
                    NavigationLink("Backup") { BackupView() }
                    NavigationLink("Privacy and Night mode") { PhonePrivacySettingsView() }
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

/// The Models row on the main Settings screen: an Update ready badge, or what is downloading.
private struct ModelsRowLabel: View {
    @Environment(ModelStore.self) private var modelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Models")
                Spacer()
                if modelStore.anyUpdateReady {
                    Text("Update ready")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                }
            }
            if let progress = modelStore.defaultImageProgress {
                Text("Getting the photo model: \(progress.formatted(.percent.precision(.fractionLength(0))))")
                    .font(.caption).foregroundStyle(.secondary)
                ProgressView(value: progress)
            } else if let wait = modelStore.prepareWait {
                Text(ModelUpdates.CardStatus.waiting(wait).words).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Settings > Chat.
struct ChatSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                VStack(alignment: .leading) {
                    Slider(value: $settings.temperature, in: 0.1...1.5, step: 0.05)
                    Text(String(format: "%.2f (starts at 0.80)", settings.temperature))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Temperature")
            } footer: {
                Text("Higher is looser and more surprising; lower is steadier. The consistency check lives in Persona.")
            }
        }
        .navigationTitle("Chat")
    }
}

/// Settings > Photos: how her photos look and behave. Which model draws them is in Models.
struct PhotoSettingsView: View {
    @AppStorage("imageStyle") private var imageStyle = ImagePrompt.Style.painterly.rawValue
    @AppStorage("faceTouchUp") private var faceTouchUp = true
    @AppStorage("showPose") private var showPose = true
    @AppStorage(FeatureFlags.chatPhotoFix) private var chatPhotoFix = true
    @AppStorage(FeatureFlags.seeCheckedPhoto) private var seeCheckedPhoto = true

    var body: some View {
        Form {
            Section {
                Picker("Photo style", selection: $imageStyle) {
                    ForEach(ImagePrompt.Style.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Face touch-up and film grain", isOn: $faceTouchUp)
                Toggle("Show her pose as a photo", isOn: $showPose)
                NavigationLink("Intimate reference") { PrivateReferenceView() }
            } footer: {
                Text("Show her pose as a photo: when she describes how she's posing, a photo of it comes with her message (she's an adult; same look, seed and rooms as her other photos). Photos are rendered on this phone and stay inside Hope.")
            }
            Section {
                Toggle("Chat photos: only her, or her and you", isOn: $chatPhotoFix)
                Toggle("See a chat photo while it's checked", isOn: $seeCheckedPhoto)
            } header: {
                Text("Chat photos")
            } footer: {
                Text("Only her, or her and you: on, a chat photo is only her, or her and an adult man when the photo is of the two of you. If the picture shows another woman or a broken body, it is drawn once more and the worse one is dropped. Off uses the previous chat photos. See a chat photo while it's checked: on, that picture stays on screen during the check, with Keep and Let it go. Keep holds it even when the check would drop it for another woman or a broken body. Let it go, or no tap, leaves the check to decide. A picture that may show anyone under 18 is dropped, and Keep is not offered for it. Off leaves the picture hidden until the check is done.")
            }
            PhotoShapeSection()
        }
        .navigationTitle("Photos")
    }
}

/// Settings > Studio: the tools outside the chat, and what she brings back from the Found gallery.
struct StudioSettingsView: View {
    @AppStorage(FeatureFlags.eroticLiterature) private var eroticLiterature = true
    @AppStorage(FoundLibrary.frequencyKey) private var foundFrequency = FoundFrequency.default.rawValue

    var body: some View {
        Form {
            Section {
                Toggle("Erotic literature", isOn: $eroticLiterature)
            } footer: {
                Text("Shows Erotic literature in the Studio. She writes an original story of about a five-minute read on this phone. Everyone in it is a fictional adult, never a real person. Off hides the tool. Stories already on this phone stay on this phone.")
            }
            StudioPhotoSection()
            GIFMotionSection()
            Section {
                NavigationLink("Nightly comic") { NightlyComicSettingsView() }
            }
            Section {
                Picker("Show me what I've sent her", selection: $foundFrequency) {
                    ForEach(FoundFrequency.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
            } footer: {
                Text("Links, files and photos you send her are kept quietly in the Found gallery. She shows you one now and then as her own message, never the same one twice until she has shown you all of them, and only while Hope is open. Sometimes is about once every three hours at most; Often is hourly; Rarely about twice a day. Off keeps them in the gallery only. \"Show me one now\" in the gallery works whatever this says.")
            }
        }
        .navigationTitle("Studio")
    }
}

/// Settings > Privacy and Night mode.
struct PhonePrivacySettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle("Face ID lock", isOn: $settings.faceIDLock)
                NavigationLink {
                    DecoySettingsView()
                } label: {
                    LabeledContent("Decoy journal", value: settings.decoyActive ? "On" : "Off")
                }
            } footer: {
                Text("Hope makes no network calls once the model is checked, except the model downloads and update checks you start in Models. It never sends notifications.")
            }
            NightModeStartSection(showsFooter: true)
        }
        .navigationTitle("Privacy and Night mode")
    }
}

/// Zip import and picking photos to caption. Both default on. Off only hides the control.
private struct StudioPhotoSection: View {
    @AppStorage(FeatureFlags.zipPhotoImport) private var zipPhotoImport = true
    @AppStorage(FeatureFlags.galleryCaptionPick) private var galleryCaptionPick = true

    var body: some View {
        Section {
            Toggle("Zip import", isOn: $zipPhotoImport)
            Toggle("Select photos to caption", isOn: $galleryCaptionPick)
        } footer: {
            Text("Zip import shows From a zip in Studio > Captioned photos. A zip's photos are added there after you confirm anyone in them is an adult, and they stay inside Hope. Select photos to caption shows Select on Captioned photos and on Her photos. Make captions opens the caption editor for the ones you picked. On Her photos, Send to Captions copies them into Captioned photos and opens that same editor. Off hides the control. Photos already on this phone stay.")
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

    private var sortedFacts: [RememberedFact] {
        facts.sorted { a, b in
            a.pinned != b.pinned ? a.pinned : MemoryRanking.score(a.item) > MemoryRanking.score(b.item)
        }
    }

    var body: some View {
        Form {
            if let relationship = relationships.first {
                CoreEditor(relationship: relationship)
            }
            DatedMemorySection()
            NeverMentionSection()
            Section {
                ForEach(sortedFacts) { fact in
                    FactRow(fact: fact)
                }
                .onDelete { offsets in
                    let list = sortedFacts
                    for index in offsets { context.delete(list[index]) }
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
            } header: {
                Text("She remembers")
            } footer: {
                Text("Pinned memories are always in her mind; the rest fade with time by importance. New notes that update or contradict one replace it.")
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
        VStack(alignment: .leading, spacing: 6) {
            TextField("Memory", text: $fact.text, axis: .vertical)
                .onSubmit { touch() }
            HStack {
                Picker("Kind", selection: Binding(get: { fact.kind }, set: { fact.kind = $0; touch() })) {
                    ForEach(MemoryKind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .font(.caption)
                Spacer()
                Stepper("\(fact.importance)", value: Binding(get: { fact.importance }, set: { fact.importance = $0; touch() }), in: 1...5)
                    .font(.caption)
                    .fixedSize()
                    .accessibilityLabel("Importance \(fact.importance) of 5")
                Button {
                    fact.pinned.toggle()
                    touch()
                } label: {
                    Image(systemName: fact.pinned ? "pin.fill" : "pin")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(fact.pinned ? "Unpin" : "Pin")
            }
        }
        .onDisappear { try? context.save() }
    }

    private func touch() {
        fact.updatedAt = Date()
        try? context.save()
    }
}

private struct CoreEditor: View {
    @Environment(\.modelContext) private var context
    @Bindable var relationship: Relationship
    @AppStorage("consistencyCheck") private var consistencyCheck = true
    var body: some View {
        Section {
            TextField("Who she is, in your words", text: $relationship.coreSheet, axis: .vertical)
                .lineLimit(4...30)
        } header: {
            Text("Core identity")
        } footer: {
            Text("Read on every turn and never summarized away.")
        }
        Section {
            TextField("One line per example", text: $relationship.voiceExamplesText, axis: .vertical)
                .lineLimit(3...20)
        } header: {
            Text("How she texts")
        } footer: {
            Text("Example lines in her voice. Replies of hers you heart are used the same way when they fit.")
        }
        Section {
            Toggle("Check replies against her core and pinned memories", isOn: $consistencyCheck)
        } footer: {
            Text("Before a reply stands, she rereads it and fixes anything that contradicts them. Adds a moment per reply.")
        }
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

/// Settings > Models: one card each for the chat, photo and vision models, with one status and one
/// button per card, and the one updates switch. Photo look and behavior live in Settings > Photos.
struct ModelSettingsView: View {
    @Environment(ModelStore.self) private var modelStore
    @AppStorage("loadedContextTokens") private var loadedContext = 0
    @State private var photoBytes: Int64 = 0
    @State private var previousBytes: Int64 = 0
    @State private var confirmRemovePrevious = false

    var body: some View {
        Form {
            updatesSection
            chatSection
            if ChatModelChoice.offered(physicalMemory: ProcessInfo.processInfo.physicalMemory).count > 1 {
                ChatModelChoiceSection()
            }
            photoSection
            visionSection
            Section {
                NavigationLink("Advanced") { AdvancedModelSettingsView() }
            } footer: {
                Text("Your GitHub token and repository, importing a chat model from Files, replacing the chat model, and the photo prompt log.")
            }
        }
        .navigationTitle("Models")
        .onAppear(perform: measure)
        .onChange(of: modelStore.imageKind) { _, _ in measure() }
        .confirmationDialog("Remove the previous photo model?", isPresented: $confirmRemovePrevious, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                modelStore.removePreviousPhotoModel()
                measure()
            }
        } message: {
            Text("Switching back after this means downloading it again.")
        }
    }

    // MARK: Updates

    private var updatesSection: some View {
        Section {
            Picker("Updates", selection: Binding(get: { modelStore.updateMode }, set: { modelStore.updateMode = $0 })) {
                ForEach(ModelUpdates.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Button {
                modelStore.checkForUpdates()
            } label: {
                HStack {
                    Text(modelStore.checkingForUpdates ? "Checking…" : "Check for updates")
                    if modelStore.checkingForUpdates { Spacer(); ProgressView() }
                }
            }
            .disabled(modelStore.checkingForUpdates)
            if let note = modelStore.updateCheckNote {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
        } footer: {
            Text("Downloading is light. Preparing a new model for this phone is the heavy step, so with \"while charging\" it waits for the charger and a cool phone, and pauses if the phone gets hot. Photos keep using the current model the whole time. Nothing is loaded just to prepare it: your next photo does the one warm-up it needs.")
        }
    }

    // MARK: Chat

    private var chatSection: some View {
        Section("Chat model") {
            LabeledContent("Status", value: text(for: modelStore.state))
            if let installed = modelStore.installed {
                LabeledContent("Model", value: installed.displayName)
                LabeledContent("On this phone", value: ByteCountFormatter.string(fromByteCount: installed.sizeBytes, countStyle: .file))
            }
            if loadedContext > 0 {
                LabeledContent("Context", value: "\(loadedContext) tokens")
            }
            if let progress = modelStore.upgradeProgress {
                LabeledContent("Switching to the smaller file", value: progress.formatted(.percent.precision(.fractionLength(0))))
            }
        }
    }

    // MARK: Photo

    private var photoSection: some View {
        let status = photoStatus
        return Section {
            LabeledContent("Model", value: photoName)
            LabeledContent("Status", value: status.words)
            if photoBytes > 0 {
                LabeledContent("On this phone", value: ByteCountFormatter.string(fromByteCount: photoBytes, countStyle: .file))
            }
            if case .working(let what, let fraction) = activeInstall {
                VStack(alignment: .leading, spacing: 4) {
                    Text(what).font(.caption).foregroundStyle(.secondary)
                    if fraction < 1 { ProgressView(value: fraction) }
                }
            }
            primaryButton(for: status)
            if status != .ready, ModelUpdates.primaryAction(status) == .prepareNow {
                Button("Stop", role: .destructive) { stopPhotoWork() }
            }
            if let old = modelStore.previousPhotoModel {
                Button("Switch back to \(ImageModelCatalog.spec(old).displayName)") {
                    Task {
                        await modelStore.switchBackPhotoModel()
                        measure()
                    }
                }
                .disabled(isWorking)
                Button("Remove \(ImageModelCatalog.spec(old).displayName)\(previousBytes > 0 ? " (" + ByteCountFormatter.string(fromByteCount: previousBytes, countStyle: .file) + ")" : "")", role: .destructive) {
                    confirmRemovePrevious = true
                }
                .disabled(isWorking)
            }
            if let note = modelStore.imageFallbackNote {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            if modelStore.canUseSDXL {
                DisclosureGroup("Other photo models") {
                    Picker("Photo model", selection: imageKind) {
                        Text("Standard (SD 1.5)").tag(ImageModelSpec.Kind.sd15)
                        Text("SDXL (larger, slower)").tag(ImageModelSpec.Kind.sdxl)
                        Text("WAI-Illustrious (illustrated, 4.3 GB)").tag(ImageModelSpec.Kind.wai17)
                        if modelStore.imageKind == .privateModel || ModelStore.imageFilesPresent(ImageModelCatalog.privateModel) {
                            Text(modelStore.privateModelName ?? "Private model").tag(ImageModelSpec.Kind.privateModel)
                        }
                        Text("Her character model (illustrated, \(ByteCountFormatter.string(fromByteCount: CharacterModel.downloadBytes, countStyle: .file)))")
                            .tag(ImageModelSpec.Kind.character)
                    }
                    .disabled(isWorking)
                    if modelStore.imageKind != .character {
                        CharacterModelRow()
                    }
                }
            }
        } header: {
            Text("Photo model")
        } footer: {
            Text("Only one photo model is ever loaded. The one you switch away from stays on the phone so Switch back needs no download; remove it to free the space. WAI-Illustrious is under the Fair AI Public License 1.0-SD, which comes with the download.")
        }
    }

    /// The private or character install that belongs to the photo model in use (or is replacing it).
    private var activeInstall: PrivateModelInstall.Status? {
        if let status = modelStore.privateInstall { return status }
        if modelStore.imageKind == .character, let status = modelStore.characterInstall { return status }
        return nil
    }

    private var photoStatus: ModelUpdates.CardStatus {
        if let install = activeInstall {
            switch install {
            case .working(_, let fraction):
                if let wait = modelStore.prepareWait { return .waiting(wait) }
                return fraction >= 1 ? .preparing : .downloading(fraction)
            case .failed(let why):
                return .failed(why)
            case .installed:
                return .ready
            }
        }
        if modelStore.photoUpdateReady { return .updateReady(max(photoBytes, 1)) }
        if modelStore.imageKind == .character, modelStore.characterModelNeedsUpdate {
            return .updateReady(CharacterModel.downloadBytes)
        }
        if let progress = modelStore.defaultImageProgress { return .downloading(progress) }
        switch modelStore.imageState {
        case .ready: return .ready
        case .missing: return .notInstalled
        case .downloading(let f): return .downloading(f)
        case .checking: return .preparing
        case .failed(let why): return .failed(why)
        }
    }

    private var photoName: String {
        if modelStore.imageKind == .privateModel, let name = modelStore.privateModelName { return name }
        return modelStore.imageSpec.displayName
    }

    private var isWorking: Bool {
        switch photoStatus {
        case .downloading, .preparing, .waiting: true
        default: false
        }
    }

    @ViewBuilder
    private func primaryButton(for status: ModelUpdates.CardStatus) -> some View {
        switch ModelUpdates.primaryAction(status) {
        case .download:
            Button("Download") { modelStore.retryImage() }
        case .update:
            Button("Update") { startPhotoUpdate() }
        case .stop:
            Button("Stop", role: .destructive) { stopPhotoWork() }
        case .prepareNow:
            Button("Prepare now") { modelStore.prepareNow() }
        case .retry:
            Button("Try again") { retryPhotoWork() }
        case .none:
            EmptyView()
        }
    }

    private func startPhotoUpdate() {
        if modelStore.photoUpdateReady {
            modelStore.installPrivateModel()
        } else {
            modelStore.updateCharacterModel()
        }
    }

    private func stopPhotoWork() {
        if case .working = modelStore.privateInstall {
            modelStore.cancelPrivateInstall()
        } else if case .working = modelStore.characterInstall {
            modelStore.cancelCharacterInstall()
        }
    }

    private func retryPhotoWork() {
        if case .failed = modelStore.privateInstall {
            modelStore.installPrivateModel()
        } else if modelStore.imageKind == .character, case .failed = modelStore.characterInstall {
            modelStore.installCharacterModel()
        } else {
            modelStore.retryImage()
        }
    }

    private func measure() {
        let current = ModelStore.imageFolder(modelStore.imageKind)
        let old = modelStore.previousPhotoModel.map { ModelStore.imageFolder($0) }
        Task.detached(priority: .utility) {
            let current = ModelStore.bytesAlreadyStaged(current)
            let previous = old.map { ModelStore.bytesAlreadyStaged($0) } ?? 0
            await MainActor.run {
                photoBytes = current
                previousBytes = previous
            }
        }
    }

    private var imageKind: Binding<ImageModelSpec.Kind> {
        // While her character model downloads, the picker shows it chosen (it only becomes the photo
        // model once it is installed), and tapping it again doesn't restart the download.
        Binding(get: {
            if case .working = modelStore.characterInstall { return .character }
            return modelStore.imageKind
        }, set: { kind in
            if kind == .character, case .working = modelStore.characterInstall { return }
            Task {
                await ImageEngine.shared.unload()
                modelStore.useImageModel(kind)
            }
        })
    }

    // MARK: Vision

    private var visionSection: some View {
        Section {
            LabeledContent("Model", value: modelStore.visionSpec.displayName)
            LabeledContent("Status", value: text(for: modelStore.visionState))
            LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: modelStore.visionSpec.sizeBytes, countStyle: .file))
            switch modelStore.visionState {
            case .missing:
                Button("Download") { modelStore.startVisionDownload() }
            case .failed:
                Button("Try again") { modelStore.retryVision() }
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
}

/// Settings > Models > Advanced: setup and repair tools that aren't needed day to day.
struct AdvancedModelSettingsView: View {
    @Environment(ModelStore.self) private var modelStore
    @State private var confirmReplace = false
    @State private var importing = false

    var body: some View {
        Form {
            if modelStore.canUseSDXL {
                PrivateModelSection()
            }
            Section {
                LabeledContent("This phone gets", value: modelStore.recommended.displayName)
                if let installed = modelStore.installed {
                    LabeledContent("Checked", value: installed.checkedAt.formatted(date: .abbreviated, time: .shortened))
                }
                Button("Import a chat model from Files") { importing = true }
                Button("Replace the chat model", role: .destructive) { confirmReplace = true }
            } header: {
                Text("Chat model")
            } footer: {
                Text("Replace deletes the chat model on this phone and shows the download screen again. Photo and vision models are not touched.")
            }
            Section {
                NavigationLink("Photo prompts (this phone only)") { PhotoDebugView() }
            }
        }
        .navigationTitle("Advanced")
        .confirmationDialog("Delete the chat model and download it again?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Replace the chat model", role: .destructive) {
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
                    // A built-in token isn't put back after he removes it.
                    UserDefaults.standard.set(true, forKey: "privateTokenRemovedByHim")
                    saved = false
                }
            } else {
                SecureField("Paste a fine-grained read-only token", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save token") {
                    saved = PrivateModelToken.save(token)
                    if saved { UserDefaults.standard.set(false, forKey: "privateTokenRemovedByHim") }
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
                installButton(title: modelStore.imageKind == .privateModel ? "Download the latest release now" : "Download and use")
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

/// Overnight comic: off by default. The phone needs to stay plugged in for the work to run.
struct NightlyComicSettingsView: View {
    @State private var settings = NightlyComicStore.settings

    var body: some View {
        Form {
            Section {
                Toggle("Nightly comic", isOn: $settings.enabled)
                Stepper("Pages: \(settings.pageCount)", value: $settings.pageCount, in: 1...Comics.maxPages)
                Stepper("Ready by \(hour(settings.readyByHour))", value: $settings.readyByHour, in: 0...23)
            } footer: {
                Text("Each night she writes a new \(settings.pageCount)-page comic from the last comic's premise, the pictures you've hearted, and your recent conversation. \(NightlyComic.durationLabel(pageCount: settings.pageCount)) of drawing, so leave the phone plugged in overnight; it pauses if the phone gets too warm and picks up when it cools or when you open Hope. If it isn't finished by morning, Comics offers a Finish now button. While it runs, a discreet system banner may appear; no ready notice is sent. Off by default. Adults only, always.")
            }
            if settings.enabled {
                // Offered when the comic is scheduled (t269u): iOS rarely gives Hope enough time with it
                // closed, so the reliable way is Night mode, with Hope open on the charger.
                Section {
                    Button {
                        NightModeController.shared.start()
                    } label: {
                        Label(NightModeController.shared.isActive ? "Night mode is on" : "Start Night mode at bedtime",
                              systemImage: "moon.zzz")
                    }
                } footer: {
                    Text("iOS doesn't let a big picture job run with Hope closed, so the comic may not get made overnight on its own. Before bed, start Night mode and leave Hope open on the charger: the screen goes almost black and the comic starts at midnight.")
                }
            }
        }
        .navigationTitle("Nightly comic")
        .onChange(of: settings) {
            NightlyComicStore.settings = settings
            NightlyComicScheduler.shared.schedule()
        }
        .onAppear { settings = NightlyComicStore.settings }
    }

    private func hour(_ h: Int) -> String {
        var c = DateComponents()
        c.hour = h
        let date = Calendar.current.date(from: c) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}

/// Her character model (t139): downloaded on demand from the private release, with byte progress,
/// Stop, and carry-on after a stop or when he leaves the app.
struct CharacterModelRow: View {
    @Environment(ModelStore.self) private var modelStore

    var body: some View {
        switch modelStore.characterInstall {
        case .working(let what, let fraction):
            VStack(alignment: .leading, spacing: 6) {
                Text("Her character model: \(what)").font(.footnote)
                ProgressView(value: fraction)
                Text(fraction.formatted(.percent.precision(.fractionLength(0)))).font(.caption2).foregroundStyle(.secondary)
            }
            Button("Stop the download", role: .destructive) { modelStore.cancelCharacterInstall() }
        case .failed(let why):
            Text("Her character model: \(why)").font(.footnote).foregroundStyle(.red)
            Button("Download her character model") { modelStore.installCharacterModel() }
        case .installed:
            Text("Her character model is installed. Photos now use it.").font(.footnote)
        case nil:
            if modelStore.characterModelNeedsUpdate {
                Text("An older character model is on this phone. Hope downloads the new one and replaces it. Photos stay on the model you picked.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Download the new character model (\(ByteCountFormatter.string(fromByteCount: CharacterModel.downloadBytes, countStyle: .file)))") {
                    modelStore.updateCharacterModel()
                }
            } else if modelStore.imageKind == .character {
                Text("Photos use her character model.").font(.footnote).foregroundStyle(.secondary)
            } else if !ModelStore.imageFilesPresent(ImageModelCatalog.character) {
                Button("Download her character model (\(ByteCountFormatter.string(fromByteCount: CharacterModel.downloadBytes, countStyle: .file)))") {
                    modelStore.installCharacterModel()
                }
            } else {
                Text("Her character model is on this phone. Photos stay on the model you picked.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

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
                    NavigationLink("What she notices") { WorldContextSettingsView() }
                    NavigationLink("Her voice") { HerVoiceSettingsView() }
                }
                Section("What she makes") {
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
                    NavigationLink("Privacy") { PhonePrivacySettingsView() }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        // While Settings is open, the model guide shows from here (a sheet can't open behind it).
        .modifier(ModelGuideHost(inSettings: true))
        .onAppear { ModelGuideCenter.shared.settingsVisible = true }
        .onDisappear { ModelGuideCenter.shared.settingsVisible = false }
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

/// Temperature, in Settings > Models > Advanced (it used to be Settings > Chat).
struct TemperatureSection: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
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
}

/// Settings > Photos: how her photos look and behave. Which model draws them is in Models.
struct PhotoSettingsView: View {
    @Environment(ModelStore.self) private var modelStore
    @AppStorage("imageStyle") private var imageStyle = ImagePrompt.Style.painterly.rawValue
    @AppStorage("faceTouchUp") private var faceTouchUp = true
    @AppStorage("faceDetail") private var faceDetail = true
    @AppStorage("photoUpscale") private var photoUpscale = true
    @AppStorage("handDetail") private var handDetail = true
    @AppStorage("photoMoreSteps") private var photoMoreSteps = true
    @State private var upscaler = UpscalerModel.shared
    @AppStorage("hisLook") private var hisLook = ""
    @AppStorage(ChatController.photoCheckKey) private var photoCheck = false
    @AppStorage(ChatController.lookKeptKey) private var lookKept = false
    @AppStorage(ChatController.heartHintsKey) private var heartHints = true
    @Environment(\.modelContext) private var context
    @State private var confirmForget = false
    @State private var forgotten = false

    var body: some View {
        Form {
            Section {
                NavigationLink("Her photo model") { ModelSettingsView() }
            }
            Section {
                // Illustrated models (his own model, her character model, WAI-Illustrious) draw in
                // their own style and ignore this.
                if !modelStore.imageSpec.illustrated {
                    Picker("Photo style", selection: $imageStyle) {
                        ForEach(ImagePrompt.Style.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                    }
                }
                Toggle("More detail (28 steps)", isOn: $photoMoreSteps)
                Toggle("Face detail pass", isOn: $faceDetail)
                Toggle("Hand detail pass", isOn: $handDetail)
                Toggle("Sharper photos (upscaler)", isOn: $photoUpscale)
                if photoUpscale {
                    HStack {
                        Text(upscaler.statusText).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if !UpscalerModel.isInstalled, !upscaler.isWorking {
                            Button("Download") { upscaler.download() }.buttonStyle(.borderless).font(.caption)
                        }
                    }
                }
                Toggle(modelStore.imageSpec.illustrated ? "Face touch-up" : "Face touch-up and film grain", isOn: $faceTouchUp)
                NavigationLink("Intimate reference") { PrivateReferenceView() }
            } footer: {
                Text("Face detail pass: after a photo is drawn, the face is redrawn larger with the same model and blended back in. Sharper eyes and features; about 40% longer per photo, no extra model load. Skipped when the face is already large or none is found. Hand detail pass: the same for the largest hand, when one is found.\n\n" + "More detail: 28 drawing steps instead of 20 for finer detail, about 40% longer per photo.\n\n" + "Sharper photos: after the photo model is done, an upscaler redraws the photo at twice the size with cleaner lines (about 9 MB, once). Adds 10 to 30 seconds; skipped while the phone is hot, and on photo-real models (it is made for illustrated pictures).\n\n" + "Photos in the chat come only when you ask: tap the camera beside the message box, then send what you'd like. Photos are rendered on this phone and stay inside Hope.")
            }
            Section {
                TextField("Hair, build, facial hair (comma separated)", text: $hisLook, axis: .vertical)
            } header: {
                Text("Your look")
            } footer: {
                Text("Used for the man when a photo is of the two of you, so he's drawn as you and not as a second her. A few comma-separated words work best. Kept on this phone only.")
            }
            Section {
                Toggle("Check each photo", isOn: $photoCheck)
            } footer: {
                Text("On: after each chat photo the vision model looks at it and redraws it once if it's wrong. That's another model load, so it adds heat and waiting. Off: long-press a photo and tap Redraw when you want another.")
            }
            Section {
                Button("Forget kept look") { ChatController.forgetLook(context: context) }
                    .disabled(!lookKept)
                Toggle("Hints from hearted photos", isOn: $heartHints)
                Button(forgotten ? "Redraws forgotten" : "Forget redraws and deletes") { confirmForget = true }
                    .disabled(forgotten)
                    .confirmationDialog("Forget which photos you redrew or deleted?", isPresented: $confirmForget, titleVisibility: .visible) {
                        Button("Forget them", role: .destructive) {
                            ChatController.forgetRejected(context: context)
                            forgotten = true
                        }
                    } message: {
                        Text("Photos stay as they are. Only the \"less of this\" words go.")
                    }
            } header: {
                Text("Start fresh")
            } footer: {
                Text("Forget kept look: after Keep this look, every photo starts from that photo's seed. This goes back to a new random seed for each photo. Hints from hearted photos: off, the words from photos you hearted are no longer added (your hearts stay). Forget redraws and deletes: clears the \"less of this\" words learned from photos you redrew or deleted.")
            }
            PhotoShapeSection()
        }
        .navigationTitle("Her camera")
    }
}

/// Settings > Studio: the tools outside the chat, and what she brings back from the Found gallery.
struct StudioSettingsView: View {
    @AppStorage(FoundLibrary.frequencyKey) private var foundFrequency = FoundFrequency.default.rawValue

    var body: some View {
        Form {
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

/// Settings > Privacy. Night mode starts from Jobs.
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
                NavigationLink("Intruder photos") { IntruderLogView() }
            } footer: {
                Text("Hope makes no network calls once the model is checked, except the model downloads and update checks you start in Models, and the weather (a rough location to Apple) if you turn it on in What she notices. It never sends notifications.")
            }
            AutoLockSection()
        }
        .navigationTitle("Between us")
    }
}

struct PersonaEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(ModelStore.self) private var modelStore
    @State private var profile = PersonaProfile()
    @State private var loaded = false

    private let labels: [(PersonaProfile.Field, String)] = [
        (.herName, "Her name"),
        (.relationship, "What she is to you (empty means wife)"),
        (.appearance, "Her look (short tags work best)"),
        (.personality, "Her personality"),
        (.howSheTalks, "How she talks"),
        (.sharedHistory, "Your shared history"),
        (.inJokes, "In-jokes"),
        (.hisLikes, "Your likes"),
        (.hisLimits, "Your limits"),
        (.explicitness, "How explicit she gets"),
    ]

    /// Her written look only matters to pictures on a model that isn't trained on her: her character model (or his
    /// GitHub model when its release carries her training) draws her from the training, so the field is hidden
    /// then. The saved text stays (the chat still reads it) and comes back on an untrained model. Her photos stay
    /// visible: the first is her avatar, and he can still remove one.
    private var trainedOnHer: Bool {
        !PrivateModelLikeness.isUntrained(modelStore.imageKind, hasHer: modelStore.privateLatestHasHer)
    }

    var body: some View {
        Form {
            ForEach(labels, id: \.0) { field, label in
                if field != .appearance || !trainedOnHer {
                    Section(label) {
                        TextField(label, text: binding(field), axis: .vertical)
                            .lineLimit(1...10)
                    }
                }
                // Always shown: the first photo is her avatar, and he can add or remove photos on any model.
                if field == .appearance {
                    LookReferenceSection { look in profile.appearance = look }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button("Reset her photo look") { ChatController.forgetLook(context: context) }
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
    /// A switch to a photo model without her training, waiting for his yes (`PrivateModelLikeness`).
    @State private var pendingUntrained: PendingSwitch?

    private enum PendingSwitch: Identifiable {
        case pick(ImageModelSpec.Kind), switchBack
        var id: String {
            switch self {
            case .pick(let kind): "pick-\(kind.rawValue)"
            case .switchBack: "switchBack"
            }
        }
    }

    var body: some View {
        Form {
            ModelGuideBanner()
            updatesSection
            ChatModelChoiceSection()
            photoSection
            visionSection
            Section {
                NavigationLink("Advanced") { AdvancedModelSettingsView() }
            } footer: {
                Text("Temperature, importing a chat model from Files, replacing the chat model, and the photo prompt log.")
            }
        }
        .navigationTitle("Models")
        .onAppear {
            measure()
            ModelGuideCenter.shared.announceIfNeeded()
        }
        .onChange(of: modelStore.imageKind) { _, _ in measure() }
        .confirmationDialog("Remove the previous photo model?", isPresented: $confirmRemovePrevious, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                modelStore.removePreviousPhotoModel()
                measure()
            }
        } message: {
            Text("Switching back after this means downloading it again.")
        }
        .confirmationDialog(PrivateModelLikeness.confirmTitle, isPresented: Binding(
            get: { pendingUntrained != nil }, set: { if !$0 { pendingUntrained = nil } }
        ), titleVisibility: .visible, presenting: pendingUntrained) { pending in
            Button(PrivateModelLikeness.confirmButton, role: .destructive) {
                switch pending {
                case .pick(let kind): switchPhotoModel(to: kind)
                case .switchBack: switchBack()
                }
                pendingUntrained = nil
            }
            Button("Cancel", role: .cancel) { pendingUntrained = nil }
        } message: { _ in
            Text(PrivateModelLikeness.confirmMessage)
        }
    }

    /// Leaving her character model for one without her training asks first.
    private func needsUntrainedConfirm(_ kind: ImageModelSpec.Kind) -> Bool {
        modelStore.imageKind == .character && PrivateModelLikeness.isUntrained(kind, hasHer: modelStore.privateLatestHasHer)
    }

    private func switchPhotoModel(to kind: ImageModelSpec.Kind) {
        Task {
            await ImageEngine.shared.unload()
            modelStore.useImageModel(kind)
        }
    }

    private func switchBack() {
        Task {
            await modelStore.switchBackPhotoModel()
            measure()
        }
    }

    // MARK: Updates

    private var updatesSection: some View {
        Section {
            Picker("Updates", selection: Binding(get: { modelStore.updateMode }, set: { modelStore.updateMode = $0 })) {
                ForEach(ModelUpdates.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } footer: {
            Text("Downloading is light. Preparing a new model for this phone is the heavy step, so with \"while charging\" it waits for the charger and a cool phone, and pauses if the phone gets hot. Photos keep using the current model the whole time. Nothing is loaded just to prepare it: your next photo does the one warm-up it needs.")
        }
    }

    // MARK: Photo

    private var photoSection: some View {
        let status = photoStatus
        return Section {
            LabeledContent("Model", value: photoName)
            LabeledContent("Status") {
                Text(ModelUpdates.photoHeadline(status, checked: photoChecked))
                    .foregroundStyle(status == .ready ? Color.green : (ModelUpdates.primaryAction(status) == .update ? Color.pink : Color.secondary))
            }
            if photoBytes > 0 {
                LabeledContent("On this phone", value: ByteCountFormatter.string(fromByteCount: photoBytes, countStyle: .file))
            }
            if case .working(let what, let fraction) = activeInstall {
                VStack(alignment: .leading, spacing: 4) {
                    Text(what).font(.caption).foregroundStyle(.secondary)
                    if fraction < 1 { ProgressView(value: fraction) }
                }
            }
            // One button for what's needed now: Update shows only when something newer is out.
            primaryButton(for: status)
            if status != .ready, ModelUpdates.primaryAction(status) == .prepareNow {
                Button("Stop", role: .destructive) { stopPhotoWork() }
            }
            // His GitHub model may be a plain base with no training of her: say so on its card.
            if modelStore.imageKind == .privateModel, let warning = PrivateModelLikeness.cardWarning(hasHer: modelStore.privateLatestHasHer) {
                Label(warning, systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            // His own model from his private release: the update check lives here, on its card.
            if modelStore.imageKind == .privateModel, !isWorking {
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
                } else if let checked = modelStore.privateCheckedAt {
                    Text("Last checked \(checked.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let old = modelStore.previousPhotoModel {
                Button("Switch back to \(ImageModelCatalog.spec(old).displayName)") {
                    if needsUntrainedConfirm(old) { pendingUntrained = .switchBack } else { switchBack() }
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
                NavigationLink {
                    PrivateModelTokenView()
                } label: {
                    LabeledContent("GitHub token", value: PrivateModelToken.isSaved ? "Saved" : "Not set")
                        .font(.subheadline)
                }
            }
        } header: {
            Text("Photo model")
        } footer: {
            Text("Nothing to do while it says up to date. Update appears here only when a newer model is out. Only one model is ever loaded; the one you switch away from stays for Switch back until you remove it.")
        }
    }

    /// False only for his private release before any update check, so the card never claims
    /// "up to date" without having looked.
    private var photoChecked: Bool {
        modelStore.imageKind != .privateModel || modelStore.privateCheckedAt != nil || modelStore.privateLatestTag != nil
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
            Button("Update") {
                startPhotoUpdate()
                openPhotoGuide()
            }
        case .stop:
            Button("Stop", role: .destructive) { stopPhotoWork() }
        case .prepareNow:
            Button("Prepare now") {
                modelStore.prepareNow()
                openPhotoGuide()
            }
        case .retry:
            Button("Try again") {
                retryPhotoWork()
                openPhotoGuide()
            }
        case .none:
            EmptyView()
        }
    }

    /// The step-by-step guide for the photo model being installed or updated (his own model or
    /// her character model; the stock models need no guide).
    private func openPhotoGuide() {
        let kind = modelStore.imageKind
        guard kind == .privateModel || kind == .character else { return }
        ModelGuideCenter.shared.open(.photo(kind.rawValue))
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
            if kind != modelStore.imageKind, needsUntrainedConfirm(kind) {
                pendingUntrained = .pick(kind)
                return
            }
            switchPhotoModel(to: kind)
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
    @State private var confirmRemoveSetup = false
    @State private var importing = false

    private var footer: String {
        var lines: [String] = []
        if let installed = modelStore.installed, modelStore.canRemoveSetupModel {
            let size = ByteCountFormatter.string(fromByteCount: installed.sizeBytes, countStyle: .file)
            lines.append("The setup model is the one from first setup. She doesn't use it while her own model is downloaded, so removing it frees \(size).")
        }
        if modelStore.installed != nil {
            lines.append("Replace deletes the setup model and shows the download screen again. Photo and vision models are not touched.")
        }
        return lines.joined(separator: " ")
    }

    var body: some View {
        Form {
            TemperatureSection()
            Section {
                LabeledContent("She runs on", value: modelStore.runningChatModelName ?? "Not downloaded yet")
                if let installed = modelStore.installed {
                    LabeledContent("Setup model", value: installed.displayName)
                    LabeledContent("Checked", value: installed.checkedAt.formatted(date: .abbreviated, time: .shortened))
                }
                if modelStore.canRemoveSetupModel {
                    Button("Remove the setup model", role: .destructive) { confirmRemoveSetup = true }
                }
                Button("Import a chat model from Files") { importing = true }
                if modelStore.installed != nil {
                    Button("Replace the setup model", role: .destructive) { confirmReplace = true }
                }
            } header: {
                Text("Chat model")
            } footer: {
                Text(footer)
            }
            Section {
                PhotoDiagnosticsShareButton()
                NavigationLink {
                    PhotoBoothView()
                } label: {
                    Label("Photo Booth", systemImage: "camera.aperture")
                }
            } header: {
                Text("Photo diagnostics")
            } footer: {
                Text("Send photo diagnostics makes one zip of the recent photos (settings, prompts, timings, heat, engine log, and the pictures that passed the adult check) for the share sheet. Photo Booth draws up to five test prompts on one model load and exports them the same way.")
            }
            Section {
                NavigationLink("Photo prompts (this phone only)") { PhotoDebugView() }
                NavigationLink("Picture engine log") { EngineLogView() }
            }
        }
        .navigationTitle("Advanced")
        .confirmationDialog("Remove the setup model? She keeps running on \(modelStore.runningChatModelName ?? "her model").", isPresented: $confirmRemoveSetup, titleVisibility: .visible) {
            Button("Remove the setup model", role: .destructive) {
                Task {
                    await LLMEngine.shared.unload()
                    modelStore.removeSetupModel()
                }
            }
        }
        .confirmationDialog("Delete the setup model and download it again?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Replace the setup model", role: .destructive) {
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

/// Settings > Models > Photo model > GitHub token: the read-only token for his private model
/// releases, kept only in this phone's Keychain and used only to check and download them. Removing
/// it never touches the photo model on the phone.
struct PrivateModelTokenView: View {
    @Environment(ModelStore.self) private var modelStore
    @State private var token = ""
    @State private var saved = PrivateModelToken.isSaved
    @State private var saveFailed = false
    @State private var confirmUntrained = false

    var body: some View {
        Form {
            Section {
                // The repository field was removed (2026-12-04): the default is his model repository,
                // and a repository saved on this phone before still applies.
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
            } footer: {
                Text("Used only to check for and download your own photo model from your private GitHub releases. It stays in this phone's Keychain. Removing it leaves the model on the phone.")
            }
            // Only when photos aren't on his own model already: the one-time switch to it.
            if modelStore.imageKind != .privateModel {
                Section {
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
                        installButton(title: modelStore.privateLatestHasHer == true ? "Download your GitHub model and use it" : "Download your GitHub model (not her character model)")
                    }
                } footer: {
                    Text(PrivateModelLikeness.downloadNote(hasHer: modelStore.privateLatestHasHer))
                }
            }
        }
        .navigationTitle("GitHub token")
    }

    private func installButton(title: String) -> some View {
        Button(title) {
            // Leaving her character model for a release without her training asks first.
            if modelStore.imageKind == .character,
               PrivateModelLikeness.isUntrained(.privateModel, hasHer: modelStore.privateLatestHasHer) {
                confirmUntrained = true
            } else {
                modelStore.installPrivateModel()
            }
        }
        .disabled(!saved || !PrivateModelManifest.isValidRepo(modelStore.privateRepo))
        .confirmationDialog(PrivateModelLikeness.confirmTitle, isPresented: $confirmUntrained, titleVisibility: .visible) {
            Button(PrivateModelLikeness.confirmButton, role: .destructive) { modelStore.installPrivateModel() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(PrivateModelLikeness.confirmMessage)
        }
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

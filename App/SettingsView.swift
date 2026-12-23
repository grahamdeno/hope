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

/// Creativity (the chat model's temperature), in Her mind > Advanced.
struct TemperatureSection: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            // Same saved value as before (the model's temperature); only the words changed (his ask).
            Slider(value: $settings.temperature, in: 0.1...1.5, step: 0.05) {
                Text("Creativity")
            } minimumValueLabel: {
                Text("Steady").font(.caption)
            } maximumValueLabel: {
                Text("Surprising").font(.caption)
            }
        } header: {
            Text("Creativity")
        } footer: {
            Text("How predictable or surprising her replies are.")
        }
    }
}

/// A model's name with a small status dot (green ready, orange working or update waiting, red a problem).
struct StatusDotLabel: View {
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(title)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Her camera: only what he'd change in normal use (photo model, shape, his look, intimate reference).
/// Quality passes, the photo check and the shape packs sit behind Advanced; their defaults are unchanged.
struct PhotoSettingsView: View {
    @Environment(ModelStore.self) private var modelStore
    @AppStorage("hisLook") private var hisLook = ""
    @AppStorage("hisLookPrefilled") private var hisLookPrefilled = false

    private var photoName: String {
        if modelStore.imageKind == .privateModel, let name = modelStore.privateModelName { return name }
        return modelStore.imageSpec.displayName
    }

    var body: some View {
        let shapes = modelStore.shapes
        Form {
            Section {
                NavigationLink { ModelSettingsView() } label: {
                    LabeledContent("Photo model", value: ModelSettingsView.shortName(photoName))
                }
                Picker("Photo shape", selection: Binding(get: { shapes.preference }, set: { shapes.preference = $0 })) {
                    ForEach(ShapePackStore.Preference.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("Photos come only when you tap the camera beside the message box.")
            }
            Section {
                TextField("Skin tone, hair, build, facial hair", text: $hisLook, axis: .vertical)
            } header: {
                Text("Your look")
            } footer: {
                Text("Used whenever a man is in a photo. If it names no skin tone, \"\(HisLook.defaultTone)\" is added.")
            }
            Section {
                NavigationLink("Intimate reference") { PrivateReferenceView() }
                NavigationLink("Advanced") { PhotoAdvancedSettingsView() }
            }
        }
        .navigationTitle("Her camera")
        .onAppear {
            // Once: an empty look is filled with the default, so he sees what the photos use and can add to it.
            if !hisLookPrefilled {
                if hisLook.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { hisLook = HisLook.defaultLook }
                hisLookPrefilled = true
            }
        }
    }
}

/// Her camera > Advanced: the quality passes, the photo check, hints from hearts and the shape packs.
struct PhotoAdvancedSettingsView: View {
    @Environment(ModelStore.self) private var modelStore
    @AppStorage("imageStyle") private var imageStyle = ImagePrompt.Style.painterly.rawValue
    @AppStorage("faceTouchUp") private var faceTouchUp = true
    @AppStorage("faceDetail") private var faceDetail = true
    @AppStorage("photoUpscale") private var photoUpscale = true
    @AppStorage("handDetail") private var handDetail = true
    @AppStorage("photoMoreSteps") private var photoMoreSteps = true
    @State private var upscaler = UpscalerModel.shared
    @AppStorage(ChatController.photoCheckKey) private var photoCheck = false
    @AppStorage(ChatController.heartHintsKey) private var heartHints = true
    @Environment(\.modelContext) private var context
    @State private var confirmPhotos = false
    @State private var photosNote: String?

    var body: some View {
        Form {
            Section {
                // Illustrated models (his own model, WAI-Illustrious) draw in their own style and ignore this.
                if !modelStore.imageSpec.illustrated {
                    Picker("Photo style", selection: $imageStyle) {
                        ForEach(ImagePrompt.Style.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                    }
                }
                Toggle("More detail (28 steps)", isOn: $photoMoreSteps)
                Toggle("Redraw the face", isOn: $faceDetail)
                Toggle("Redraw the hands", isOn: $handDetail)
                Toggle("Sharper photos", isOn: $photoUpscale)
                if photoUpscale, !UpscalerModel.isInstalled {
                    HStack {
                        Text(upscaler.statusText).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if !upscaler.isWorking {
                            Button("Download") { upscaler.download() }.buttonStyle(.borderless).font(.caption)
                        }
                    }
                }
                Toggle(modelStore.imageSpec.illustrated ? "Face touch-up" : "Face touch-up and film grain", isOn: $faceTouchUp)
            } header: {
                Text("Quality")
            } footer: {
                Text("All on by default. Turning one off makes photos a little faster.")
            }
            Section {
                Toggle("Check each photo", isOn: $photoCheck)
                Toggle("Learn from hearted photos", isOn: $heartHints)
            } footer: {
                Text("Off: long-press a photo for Redraw instead.")
            }
            PhotoShapeSection(showsPicker: false)
            // Moved off her page (design review 2, N13).
            Section {
                Button("Start fresh with her photos", role: .destructive) { confirmPhotos = true }
                if let photosNote { Text(photosNote).font(.footnote) }
            } footer: {
                Text("Her photos stay. New ones get a new random look and forget what you redrew or deleted.")
            }
        }
        .navigationTitle("Advanced")
        .confirmationDialog("Start fresh with her photos?", isPresented: $confirmPhotos, titleVisibility: .visible) {
            Button("Start fresh", role: .destructive) {
                ChatController.forgetLook(context: context)
                ChatController.forgetRejected(context: context)
                photosNote = "Her next photos start fresh."
            }
        }
    }
}

/// What she makes: what she brings back from Found, and the nightly comic. GIF motion is under Advanced.
struct StudioSettingsView: View {
    @AppStorage(FoundLibrary.frequencyKey) private var foundFrequency = FoundFrequency.default.rawValue

    var body: some View {
        Form {
            Section {
                Picker("Show me what I've sent her", selection: $foundFrequency) {
                    ForEach(FoundFrequency.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
            } footer: {
                Text("Now and then she shows you something from Found, only while Hope is open.")
            }
            Section {
                NavigationLink("Nightly comic") { NightlyComicSettingsView() }
                NavigationLink("Advanced") {
                    Form { GIFMotionSection() }.navigationTitle("Advanced")
                }
            }
        }
        .navigationTitle("What she makes")
    }
}

/// Between us: the lock, auto-lock and the decoy. Face-down lock and intruder photos are under Advanced.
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
            }
            AutoLockSection()
            Section {
                NavigationLink("Advanced") { PrivacyAdvancedView() }
            } footer: {
                Text("Hope only goes online for downloads you start and extras you turn on.")
            }
        }
        .navigationTitle("Between us")
    }
}

/// Between us > Advanced: face-down lock and intruder photos (both on by default).
struct PrivacyAdvancedView: View {
    @AppStorage(AutoLock.faceDownKey) private var faceDown = true

    var body: some View {
        Form {
            Section {
                Toggle("Lock when face down", isOn: $faceDown)
                    .onChange(of: faceDown) { AutoLock.shared.settingsChanged() }
                NavigationLink("Intruder photos") { IntruderLogView() }
            }
        }
        .navigationTitle("Advanced")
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

    /// Notes from her latest overnight review (within the last day).
    private var lastNight: [RememberedFact] {
        guard let night = facts.compactMap(\.reviewedAt).max(), Date().timeIntervalSince(night) < 86_400 else { return [] }
        return facts.filter { $0.reviewedAt == night && $0.kind != .followUp }
    }

    private var followUps: [RememberedFact] {
        facts.filter { $0.kind == .followUp }.sorted { ($0.askAfter ?? $0.createdAt) < ($1.askAfter ?? $1.createdAt) }
    }

    private var sortedFacts: [RememberedFact] {
        facts.filter { $0.kind != .followUp }.sorted { a, b in
            a.pinned != b.pinned ? a.pinned : MemoryRanking.score(a.item) > MemoryRanking.score(b.item)
        }
    }

    var body: some View {
        Form {
            if let relationship = relationships.first {
                CoreEditor(relationship: relationship)
            }
            if !lastNight.isEmpty {
                Section {
                    ForEach(lastNight) { fact in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fact.text)
                            Text(fact.kind.label).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        let list = lastNight
                        for index in offsets { context.delete(list[index]) }
                        try? context.save()
                    }
                } header: {
                    Text("New last night")
                } footer: {
                    Text("From her look back at your day. Swipe to delete any note.")
                }
            }
            if !followUps.isEmpty {
                Section {
                    ForEach(followUps) { fact in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fact.text)
                            Text(fact.askedAt != nil ? "Asked" : (fact.askAfter ?? fact.createdAt).formatted(.relative(presentation: .named)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        let list = followUps
                        for index in offsets { context.delete(list[index]) }
                        try? context.save()
                    }
                } header: {
                    Text("She'll ask how it went")
                } footer: {
                    Text("Raised once, after it happens.")
                }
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
                Text("Pinned ones always stay; the rest fade.")
            }
            if let relationship = relationships.first {
                Section {
                    SummaryEditor(relationship: relationship)
                } header: {
                    Text("Summary")
                } footer: {
                    Text("Updated by her as you talk.")
                }
            }
            Section {
                Button("Clear everything", role: .destructive) { confirmClear = true }
            } footer: {
                Text("Her persona stays.")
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
    var body: some View {
        Section {
            TextField("Who she is, in your words", text: $relationship.coreSheet, axis: .vertical)
                .lineLimit(4...30)
        } header: {
            Text("Core identity")
        } footer: {
            Text("Always in her mind.")
        }
        Section {
            TextField("One line per example", text: $relationship.voiceExamplesText, axis: .vertical)
                .lineLimit(3...20)
        } header: {
            Text("How she texts")
        } footer: {
            Text("A few example lines in her voice.")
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
            ChatModelChoiceSection()
            photoSection
            visionSection
            Section {
                // Talk mode's deeper thinking: thoughtful replies from Claude with his own API key.
                NavigationLink {
                    ThinkingCloudSettingsView()
                } label: {
                    LabeledContent("Deeper thinking", value: ThinkingCloudCenter.shared.ready ? "Claude" : "Off")
                }
                NavigationLink("Advanced") { AdvancedModelSettingsView() }
            }
        }
        .navigationTitle("Her mind")
        .onAppear {
            measure()
            ModelGuideCenter.shared.announceIfNeeded()
            // Updates are checked on their own (at most every few hours), so there's no button to tap.
            modelStore.checkForUpdatesIfStale()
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

    // MARK: Photo

    private var photoSection: some View {
        let status = photoStatus
        return Section {
            // Name with a status dot; tap it for the details (his idea: an accordion, not a list of rows).
            DisclosureGroup {
                photoDetails(status)
            } label: {
                StatusDotLabel(title: Self.shortName(photoName), color: Self.dotColor(status))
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
            if let note = modelStore.imageFallbackNote {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Photo model")
        }
    }

    @ViewBuilder
    private func photoDetails(_ status: ModelUpdates.CardStatus) -> some View {
            LabeledContent("Status", value: ModelUpdates.photoHeadline(status, checked: photoChecked))
            LabeledContent("Full name", value: photoName)
            if photoBytes > 0 {
                LabeledContent("On this phone", value: ByteCountFormatter.string(fromByteCount: photoBytes, countStyle: .file))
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
            if modelStore.canUseSDXL {
                NavigationLink {
                    PrivateModelTokenView()
                } label: {
                    LabeledContent("GitHub token", value: PrivateModelToken.isSaved ? "Saved" : "Not set")
                        .font(.subheadline)
                }
            }
    }

    /// Green ready, amber working or an update waiting, red a problem.
    static func dotColor(_ status: ModelUpdates.CardStatus) -> Color {
        switch status {
        case .ready: .green
        case .failed, .notInstalled: .red
        default: .orange
        }
    }

    /// "Private illustrated model v2 (SDXL, 1024 x 1024)" -> "Private illustrated model v2".
    /// Any spec in brackets is dropped, wherever it sits in the text.
    static func shortName(_ name: String) -> String {
        name.replacingOccurrences(of: #" \([^)]*\)"#, with: "", options: .regularExpression)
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
            DisclosureGroup {
                LabeledContent("Status", value: text(for: modelStore.visionState))
                LabeledContent("Full name", value: modelStore.visionSpec.displayName)
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: modelStore.visionSpec.sizeBytes, countStyle: .file))
                if modelStore.visionState == .ready {
                    Button("Remove", role: .destructive) { modelStore.removeVision() }
                }
            } label: {
                StatusDotLabel(title: Self.shortName(modelStore.visionSpec.displayName), color: visionDot)
            }
            switch modelStore.visionState {
            case .missing:
                Button("Download") { modelStore.startVisionDownload() }
            case .failed:
                Button("Try again") { modelStore.retryVision() }
            case .ready, .downloading, .checking:
                EmptyView()
            }
        } header: {
            Text("Seeing your photos")
        }
    }

    private var visionDot: Color {
        switch modelStore.visionState {
        case .ready: .green
        case .failed: .red
        case .missing: .gray
        case .downloading, .checking: .orange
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
            Section {
                Picker("Updates", selection: Binding(get: { modelStore.updateMode }, set: { modelStore.updateMode = $0 })) {
                    ForEach(ModelUpdates.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("Heavy preparing waits for the charger and a cool phone.")
            }
            ChatModelChoiceSection(part: .more)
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
                Text("For troubleshooting photos.")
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
                Text("Kept in this phone's Keychain.")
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
                Text("Leave the phone on the charger overnight.")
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
                    Text("Most reliable with Night mode on at bedtime.")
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

import SwiftUI
import Observation
import HopeCore

/// What the model guide checks off: things that really happened with a model on this phone.
/// Only event names, a model's file or folder name and a time are kept (UserDefaults), never
/// anything she or he wrote.
enum ModelProof {
    enum Event: String {
        /// He switched her to this chat model (key: its file name).
        case chatSwitched
        /// The chat engine loaded this file (key: file name).
        case chatLoaded
        /// A reply finished on this file (key: file name).
        case chatReplied
        /// A photo model install finished and was moved into place (key: kind).
        case photoInstalled
        /// A photo finished with this photo model (key: kind).
        case photoDrew
        /// Her voice finished playing speech on this phone (key: "voice").
        case voiceSpoke
    }

    private static func key(_ event: Event, _ id: String) -> String { "modelProof.\(event.rawValue).\(id)" }

    /// Safe from any actor: UserDefaults is thread-safe; the guide refreshes on the main actor.
    static func mark(_ event: Event, _ id: String) {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key(event, id))
        Task { @MainActor in ModelGuideCenter.shared.proofChanged() }
    }

    static func date(_ event: Event, _ id: String) -> Date? {
        let value = UserDefaults.standard.double(forKey: key(event, id))
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    /// `later` happened, and after `earlier` when `earlier` was ever recorded.
    static func happened(_ later: Event, after earlier: Event, _ id: String) -> Bool {
        guard let done = date(later, id) else { return false }
        guard let start = date(earlier, id) else { return true }
        return done >= start
    }
}

/// Opens the step-by-step guide when a new model is available or he starts setting one up, and
/// brings it back when a step that needs him comes up (download finished, model switched in) and
/// when everything is checked. Nothing here loads a model or starts work on its own.
@MainActor
@Observable
final class ModelGuideCenter {
    static let shared = ModelGuideCenter()

    enum Subject: Hashable, Identifiable {
        /// A hosted chat model, by `HostedModel.id`.
        case chat(String)
        /// A photo model install (`privateModel` or `character`), by `ImageModelSpec.Kind.rawValue`.
        case photo(String)
        /// Her speaking voice (`HerVoice`).
        case voice
        /// The adult check's face age model (`AgeEstimate`).
        case ageCheck

        var id: String {
            switch self {
            case .chat(let id): "chat:" + id
            case .photo(let kind): "photo:" + kind
            case .voice: "voice"
            case .ageCheck: "ageCheck"
            }
        }

        init?(id: String) {
            if id.hasPrefix("chat:") { self = .chat(String(id.dropFirst(5))) }
            else if id.hasPrefix("photo:") { self = .photo(String(id.dropFirst(6))) }
            else if id == "voice" { self = .voice }
            else if id == "ageCheck" { self = .ageCheck }
            else { return nil }
        }
    }

    /// The guide on screen.
    var presented: Subject?
    /// Her voice list, opened from the voice guide's Pick step.
    var showVoicePicker = false
    /// Settings is open (its own sheet hosts the guide then).
    var settingsVisible = false
    /// False while Hope is locked, behind the decoy, in the background or still setting up.
    var canPresent = false
    /// Bumped when a proof is recorded, so open guides redraw.
    private(set) var tick = 0
    /// The guide he's working through, until every step is checked or he hides it.
    private(set) var active: Subject? = UserDefaults.standard.string(forKey: "modelGuideActive").flatMap(Subject.init(id:)) {
        didSet { UserDefaults.standard.set(active?.id, forKey: "modelGuideActive") }
    }
    @ObservationIgnored weak var store: ModelStore?

    /// Set up without opening on its own (design review 2, N6): Her mind shows "1 thing to set up" and the
    /// guide opens only when he taps it there. Milestones don't pop it up either.
    private(set) var quiet = UserDefaults.standard.bool(forKey: "modelGuideQuiet") {
        didSet { UserDefaults.standard.set(quiet, forKey: "modelGuideQuiet") }
    }

    /// Something is waiting for him to set up (a new model's guide he hasn't opened).
    var needsSetup: Bool { active != nil && quiet }

    func open(_ subject: Subject) {
        active = subject
        quiet = false
        presented = subject
    }

    /// Queued for Her mind, never opened on its own.
    private func queue(_ subject: Subject) {
        active = subject
        quiet = true
        tick += 1
    }

    /// A step that needs him came up (a download finished, a photo model was switched in).
    func milestone(_ subject: Subject) {
        tick += 1
        guard active == subject, presented == nil, !quiet else { return }
        presented = subject
    }

    func proofChanged() {
        tick += 1
        // Everything checked (her first reply or first photo finished): show it all green once.
        guard let active, presented == nil, !quiet, let store, ModelGuide.isComplete(guide(active, store: store).steps) else { return }
        presented = active
    }

    /// The guide was closed. A finished one is put away; an unfinished one stays on the Models screen.
    func closed(_ subject: Subject) {
        guard let store, active == subject, ModelGuide.isComplete(guide(subject, store: store).steps) else { return }
        active = nil
    }

    /// "Stop guiding me": put away without finishing.
    func hide(_ subject: Subject) {
        if active == subject { active = nil }
        presented = nil
    }

    // MARK: Opening on its own, once per new model

    private func seen(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: "modelGuideSeen." + key) }
    private func markSeen(_ key: String) { UserDefaults.standard.set(true, forKey: "modelGuideSeen." + key) }

    /// Queues the guide once for a chat model that's new in this build, or a newer photo model. It never
    /// opens on its own (N6): Her mind shows "1 thing to set up" until he opens it.
    /// Not while another guide is still unfinished (that one waits on the Models screen).
    func announceIfNeeded() {
        guard canPresent, presented == nil, let store else { return }
        if let active, !ModelGuide.isComplete(guide(active, store: store).steps) { return }
        for id in ModelGuide.newChatModelIDs {
            guard let model = HostedCatalog.all.first(where: { $0.id == id }), !seen("chat." + id) else { continue }
            markSeen("chat." + id)
            if store.hosted.choice.hosted == model, HostedModelStore.isReady(model) { continue }
            queue(.chat(id))
            return
        }
        if !seen("voice." + HerVoice.tag) {
            markSeen("voice." + HerVoice.tag)
            if !VoiceModelStore.isInstalled {
                queue(.voice)
                return
            }
        }
        // The adult check's face model downloads on its own, quietly; there's nothing for him to do (N6).
        if !seen("age." + AgeEstimate.tag) {
            markSeen("age." + AgeEstimate.tag)
            AgeModel.shared.downloadOnceIfNeeded()
        }
        if store.photoUpdateReady, let tag = store.privateLatestTag, !seen("photo.private." + tag) {
            markSeen("photo.private." + tag)
            queue(.photo(ImageModelSpec.Kind.privateModel.rawValue))
            return
        }
        if store.imageKind == .character, store.characterModelNeedsUpdate, store.characterInstall == nil,
           !seen("photo.character." + CharacterModel.tag) {
            markSeen("photo.character." + CharacterModel.tag)
            queue(.photo(ImageModelSpec.Kind.character.rawValue))
        }
    }

    // MARK: Steps from the phone's real state

    struct Guide {
        let title: String
        let steps: [ModelGuide.Step]
    }

    func guide(_ subject: Subject, store: ModelStore) -> Guide {
        switch subject {
        case .chat(let id):
            guard let model = HostedCatalog.all.first(where: { $0.id == id }) else { return Guide(title: "Model", steps: []) }
            let name = Self.chatName(model)
            let file = model.fileName
            let phase: ModelGuide.DownloadPhase
            switch store.hosted.state(model) {
            case .missing: phase = .missing
            case .downloading(let fraction): phase = fraction >= 1 ? .checking : .downloading(fraction, store.hosted.detail(model))
            case .checking: phase = .checking
            case .ready: phase = HostedModelStore.isReady(model) ? .ready : .checking
            case .failed(let why): phase = .failed(why)
            }
            let input = ModelGuide.ChatInput(
                name: name,
                sizeText: ByteCountFormatter.string(fromByteCount: model.size, countStyle: .file),
                download: phase,
                isChosen: store.hosted.choice.hosted == model,
                loadedSinceSwitch: ModelProof.happened(.chatLoaded, after: .chatSwitched, file),
                repliedSinceSwitch: ModelProof.happened(.chatReplied, after: .chatSwitched, file)
            )
            return Guide(title: "Set up \(name)", steps: ModelGuide.chatSteps(input))
        case .photo(let raw):
            guard let kind = ImageModelSpec.Kind(rawValue: raw) else { return Guide(title: "Photo model", steps: []) }
            let name = Self.photoName(kind, store: store)
            let input = ModelGuide.PhotoInput(
                name: name,
                phase: Self.photoPhase(kind, store: store),
                isActive: store.imageKind == kind,
                drewSinceInstall: ModelProof.happened(.photoDrew, after: .photoInstalled, raw),
                shapes: Self.shapesPhase(kind, store: store)
            )
            return Guide(title: "Set up \(name)", steps: ModelGuide.photoSteps(input))
        case .voice:
            let voice = VoiceCenter.shared
            let input = ModelGuide.VoiceInput(
                sizeText: VoiceModelStore.approximateSize,
                download: VoiceModelStore.shared.guidePhase,
                voiceChosen: voice.voiceChosen,
                voiceName: HerVoice.option(voice.voiceID).name,
                spoke: ModelProof.date(.voiceSpoke, "voice") != nil,
                readAloud: voice.readAloud
            )
            return Guide(title: "Give her a voice", steps: ModelGuide.voiceSteps(input))
        case .ageCheck:
            let phase: ModelGuide.DownloadPhase
            switch AgeModel.shared.state {
            case .missing: phase = .missing
            case .working(_, let fraction): phase = .downloading(fraction, nil)
            case .ready: phase = .ready
            case .failed(let why): phase = .failed(why)
            }
            return Guide(title: "Faster adult check", steps: ModelGuide.ageCheckSteps(phase))
        }
    }

    static func chatName(_ model: HostedModel) -> String {
        ChatModelChoice.allCases.first { $0.hosted == model }?.label ?? model.displayName
    }

    static func photoName(_ kind: ImageModelSpec.Kind, store: ModelStore) -> String {
        switch kind {
        case .privateModel: store.privateModelName ?? "your photo model"
        case .character: "her character model"
        default: ImageModelCatalog.spec(kind).displayName
        }
    }

    private static func needsUpdate(_ kind: ImageModelSpec.Kind, store: ModelStore) -> Bool {
        switch kind {
        case .privateModel:
            store.privateModelNeedsUpdate
                || ModelUpdates.isNewRelease(latest: store.privateLatestTag, installed: UserDefaults.standard.string(forKey: "privateModelTag"))
        case .character: store.characterModelNeedsUpdate
        default: false
        }
    }

    static func install(_ kind: ImageModelSpec.Kind, store: ModelStore) -> PrivateModelInstall.Status? {
        kind == .privateModel ? store.privateInstall : (kind == .character ? store.characterInstall : nil)
    }

    private static func photoPhase(_ kind: ImageModelSpec.Kind, store: ModelStore) -> ModelGuide.PhotoPhase {
        switch install(kind, store: store) {
        case .working(let what, let fraction)?:
            if fraction >= 1, let gate = store.prepareWait { return .waiting(ModelUpdates.CardStatus.waiting(gate).words) }
            return fraction >= 1 ? .preparing(what) : .downloading(fraction, what)
        case .failed(let why)?:
            return .failed(why)
        case .installed?, nil:
            if needsUpdate(kind, store: store) { return .available }
            return ModelStore.imageFilesPresent(ImageModelCatalog.spec(kind)) ? .installed : .available
        }
    }

    private static func shapesPhase(_ kind: ImageModelSpec.Kind, store: ModelStore) -> ModelGuide.ExtraPhase {
        let shapes: [ImageShape] = [.portrait, .landscape]
        if shapes.allSatisfy({ ShapePackStore.isInstalled(kind, $0) }), !ShapePackStore.needsUpdate(kind) { return .ready }
        let states = shapes.map { store.shapes.state(kind, $0) }
        if states.contains(where: { if case .working = $0 { true } else { false } }) { return .working }
        if states.contains(where: { if case .failed = $0 { true } else { false } }) { return .failed }
        return .missing
    }

    // MARK: Step buttons

    func perform(_ action: ModelGuide.Action, for subject: Subject, store: ModelStore) {
        switch subject {
        case .chat(let id):
            guard let model = HostedCatalog.all.first(where: { $0.id == id }) else { return }
            switch action {
            case .download, .retry: store.hosted.download(model)
            case .stop: store.hosted.cancel(model)
            case .use:
                // Same as Use on the Chat model card: the old model unloads now, the new one loads
                // on her next reply. Never two chat models in memory.
                guard HostedModelStore.isReady(model),
                      let target = ChatModelChoice.allCases.first(where: { $0.hosted == model }) else { return }
                store.hosted.choice = target
                Task { await LLMEngine.shared.unload() }
            case .prepareNow, .chooseVoice: break
            case .gotIt: presented = nil
            }
        case .photo(let raw):
            guard let kind = ImageModelSpec.Kind(rawValue: raw) else { return }
            switch action {
            case .download, .retry:
                if kind == .privateModel {
                    store.installPrivateModel()
                } else if kind == .character {
                    // An older release on the phone is replaced beside it; with none, it installs and becomes the photo model.
                    if ModelStore.imageFilesPresent(ImageModelCatalog.character) { store.updateCharacterModel() } else { store.installCharacterModel() }
                }
            case .stop:
                if kind == .privateModel { store.cancelPrivateInstall() } else if kind == .character { store.cancelCharacterInstall() }
            case .prepareNow: store.prepareNow()
            case .use, .chooseVoice: break
            case .gotIt: presented = nil
            }
        case .voice:
            switch action {
            case .download, .retry: VoiceModelStore.shared.download()
            case .stop: VoiceModelStore.shared.cancel()
            case .chooseVoice: showVoicePicker = true
            case .gotIt: presented = nil
            case .use, .prepareNow: break
            }
        case .ageCheck:
            switch action {
            case .download, .retry: AgeModel.shared.download()
            case .gotIt: presented = nil
            default: break
            }
        }
    }
}

/// Presents the guide from the main screen, or from Settings while Settings is open.
struct ModelGuideHost: ViewModifier {
    let inSettings: Bool

    func body(content: Content) -> some View {
        let center = ModelGuideCenter.shared
        content.sheet(item: Binding(
            get: { center.canPresent && center.settingsVisible == inSettings ? center.presented : nil },
            set: { value in
                // Hidden because Hope went to the background or Settings opened: keep it, it comes back.
                if value == nil, center.canPresent, center.settingsVisible == inSettings { center.presented = nil }
            }
        )) { subject in
            ModelGuideSheet(subject: subject)
        }
    }
}

struct ModelGuideSheet: View {
    let subject: ModelGuideCenter.Subject
    @Environment(ModelStore.self) private var modelStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let center = ModelGuideCenter.shared
        let _ = center.tick
        let guide = center.guide(subject, store: modelStore)
        let complete = ModelGuide.isComplete(guide.steps)
        let progress = ModelGuide.progress(guide.steps)
        let required = guide.steps.filter { !$0.optional }
        let doneCount = required.filter { $0.mark == .done }.count
        // The one step that matters now: a problem first, then what's running or waiting, then the next to do.
        let current = guide.steps.first { $0.mark == .failed }
            ?? guide.steps.first { $0.mark == .now || $0.mark == .waiting }
            ?? required.first { $0.mark != .done }
        NavigationStack {
            List {
                // One status line, one bar, one plain message and one button (his ask); the steps are behind a tap.
                Section {
                    if complete || current == nil {
                        Label("All set", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                            .font(.headline)
                    } else if let current {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(ModelSettingsView.shortName(current.title)).font(.headline)
                            ProgressView(value: Double(doneCount), total: Double(max(required.count, 1)))
                                .tint(current.mark == .failed ? .red : .accentColor)
                            Text(Self.plain(current))
                                .font(.footnote)
                                .foregroundStyle(current.mark == .failed ? Color.red : Color.secondary)
                            if let action = current.action {
                                Button(ModelGuideStepRow.label(action, step: current),
                                       role: action == .stop ? ButtonRole.destructive : nil) {
                                    center.perform(action, for: subject, store: modelStore)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(action == .stop ? Color.red : Theme.accent)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                Section {
                    DisclosureGroup("All steps (\(doneCount) of \(required.count) done)") {
                        ForEach(Array(guide.steps.enumerated()), id: \.element.id) { index, step in
                            ModelGuideStepRow(number: index + 1, step: step) { action in
                                center.perform(action, for: subject, store: modelStore)
                            }
                        }
                        if !complete {
                            Button("Stop guiding me for this model", role: .destructive) { center.hide(subject) }
                        }
                    }
                }
            }
            .navigationTitle(ModelSettingsView.shortName(guide.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationDestination(isPresented: Binding(get: { center.showVoicePicker }, set: { center.showVoicePicker = $0 })) {
                HerVoiceSettingsView()
            }
        }
        .onDisappear {
            center.showVoicePicker = false
            center.closed(subject)
        }
    }
}

extension ModelGuideSheet {
    /// The current step's message in plain words: a known technical failure becomes what it means for him.
    static func plain(_ step: ModelGuide.Step) -> String {
        let text = step.detail
        if step.mark == .failed {
            if text.contains("manifest.json") { return "The newest release isn't a photo model. Your current model keeps working." }
            if text.localizedCaseInsensitiveContains("token") { return "Your GitHub token is missing or expired. Add it under Her mind > Advanced." }
            if text.localizedCaseInsensitiveContains("SHA-256") || text.localizedCaseInsensitiveContains("checksum") {
                return "A file came down damaged. Try again fetches only that file."
            }
            if let cut = text.range(of: ". ") { return String(text[..<cut.upperBound]).trimmingCharacters(in: .whitespaces) }
        }
        return ModelSettingsView.shortName(text)
    }
}

private struct ModelGuideStepRow: View {
    let number: Int
    let step: ModelGuide.Step
    let act: (ModelGuide.Action) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon.font(.title3).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(number). \(step.title)")
                    .font(.body.weight(step.mark == .now || step.mark == .failed ? .semibold : .regular))
                    .foregroundStyle(step.mark == .todo ? Color.secondary : Color.primary)
                Text(step.detail)
                    .font(.footnote)
                    .foregroundStyle(step.mark == .failed ? Color.red : Color.secondary)
                if let action = step.action {
                    Button(Self.label(action, step: step), role: action == .stop ? ButtonRole.destructive : nil) { act(action) }
                        .buttonStyle(.borderedProminent)
                        .tint(action == .stop ? Color.red : Theme.accent)
                        .controlSize(.small)
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var icon: some View {
        switch step.mark {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .now: Image(systemName: "arrow.right.circle.fill").foregroundStyle(Color.accentColor)
        case .waiting: Image(systemName: "clock.fill").foregroundStyle(.orange)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .todo: Image(systemName: "circle").foregroundStyle(.secondary)
        }
    }

    static func label(_ action: ModelGuide.Action, step: ModelGuide.Step) -> String {
        switch action {
        case .download: "Download"
        case .stop: "Stop"
        case .retry: "Try again"
        case .use: "Switch now"
        case .prepareNow: "Prepare now"
        case .gotIt: "Got it"
        case .chooseVoice: "Choose her voice"
        }
    }
}

/// Settings > Models: the unfinished guide, to pick it up again.
struct ModelGuideBanner: View {
    @Environment(ModelStore.self) private var modelStore

    var body: some View {
        let center = ModelGuideCenter.shared
        let _ = center.tick
        if let active = center.active {
            let guide = center.guide(active, store: modelStore)
            let progress = ModelGuide.progress(guide.steps)
            let complete = ModelGuide.isComplete(guide.steps)
            Section {
                Button {
                    center.open(active)
                } label: {
                    HStack {
                        Image(systemName: complete ? "checkmark.seal.fill" : "list.number")
                            .foregroundStyle(complete ? Color.green : Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ModelSettingsView.shortName(guide.title)).foregroundStyle(.primary)
                            Text(complete ? "All done" : "Step \(progress.current) of \(progress.total) · tap to see what's next")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

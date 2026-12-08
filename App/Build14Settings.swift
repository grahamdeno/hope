import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import HopeCore

/// The one Chat model card: what she runs on at the top (status, size, context), then any other
/// chat model still on the phone, plainly marked "Fallback, not in use" with Remove, then Faster
/// replies and its small helper model.
struct ChatModelChoiceSection: View {
    /// Her mind shows only what she runs on; Advanced shows the other models, Faster replies and the numbers.
    enum Part { case main, more }
    var part: Part = .main
    @Environment(ModelStore.self) private var modelStore
    @AppStorage("loadedContextTokens") private var loadedContext = 0
    @State private var stats: ReplyStats?
    @State private var hasDraft = false
    @State private var confirmRemoveSetup = false

    private static func plainName(_ choice: ChatModelChoice) -> String {
        switch choice {
        case .lexi: "Lexi"
        case .stheno: "Stheno"
        case .lunaris: "Lunaris"
        case .wren: "Wren"
        case .wren2: "Wren 2"
        case .wren22: "Wren 2.2"
        }
    }

    private static func plainName(_ model: HostedModel) -> String {
        if model == HostedCatalog.wren { return "Wren" }
        if model == HostedCatalog.wren2 { return "Wren 2" }
        if model == HostedCatalog.wren22 { return "Wren 2.2" }
        if model == HostedCatalog.lunaris { return "Lunaris" }
        if model == HostedCatalog.stheno { return "Stheno" }
        return model.displayName
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// The model file she loads is on the phone.
    private var inUseReady: Bool {
        if let model = modelStore.hosted.choice.hosted { return HostedModelStore.isReady(model) }
        return modelStore.state == .ready && modelStore.installed != nil
    }

    var body: some View {
        let hosted = modelStore.hosted
        let inUse = hosted.choice.hosted
        Section {
            if part == .main {
                // What she actually loads now: the hosted pick only once it's on the phone.
                LabeledContent("She runs on", value: hosted.chosenURL != nil ? Self.plainName(hosted.choice) : "Lexi")
                LabeledContent("Status") {
                    Text(inUseReady ? "Ready" : status(inUse))
                        .foregroundStyle(inUseReady ? Color.green : Color.secondary)
                }
                if inUseReady {
                    LabeledContent("On this phone", value: size(inUse?.size ?? modelStore.installed?.sizeBytes ?? 0))
                }
                if let inUse, !inUseReady {
                    // Still coming down, or stopped: its download controls.
                    row(inUse, inUse: true)
                }
                if let progress = modelStore.upgradeProgress, inUse == nil {
                    LabeledContent("Switching to the smaller file", value: progress.formatted(.percent.precision(.fractionLength(0))))
                }
            } else {
                if inUseReady, loadedContext > 0 {
                    LabeledContent("Context", value: "\(loadedContext) tokens")
                }
                if let running = modelStore.runningChatModelName {
                    Text(running).font(.caption2).foregroundStyle(.secondary)
                }

                // Other chat models still on the phone: not loaded, only taking space.
                if inUse != nil, modelStore.canRemoveSetupModel, let setup = modelStore.installed {
                    fallbackRow(name: "Lexi", bytes: setup.sizeBytes, detail: setup.displayName) {
                        confirmRemoveSetup = true
                    }
                }
                ForEach([HostedCatalog.wren, HostedCatalog.wren2, HostedCatalog.wren22, HostedCatalog.lunaris, HostedCatalog.stheno]) { model in
                    if model != inUse, HostedModelStore.isReady(model) {
                        fallbackRow(name: Self.plainName(model), bytes: model.size, detail: model.displayName,
                                    use: useAction(model)) {
                            hosted.remove(model)
                        }
                    }
                }
                // The retrained Wren, to try: download it, then switch. Wren 1 stays on the phone to switch back.
                if inUse != HostedCatalog.wren2, !HostedModelStore.isReady(HostedCatalog.wren2) {
                    row(HostedCatalog.wren2, inUse: false, title: "Try Wren 2 (retrained)")
                }
                // Wren 2.2: bolder banter, more photos. Same switch-back as Wren 2.
                if inUse != HostedCatalog.wren22, !HostedModelStore.isReady(HostedCatalog.wren22) {
                    row(HostedCatalog.wren22, inUse: false, title: "Try Wren 2.2 (bolder)")
                }

                Toggle("Faster replies", isOn: Binding(get: { hosted.fasterReplies }, set: { value in
                    hosted.fasterReplies = value
                    if value { hosted.fetchDraftIfNeeded() }
                }))
                if hosted.fasterReplies || HostedModelStore.isReady(HostedCatalog.draft) {
                    row(HostedCatalog.draft, inUse: false, title: "Speed helper (small 1B model)")
                }
                if let stats {
                    LabeledContent("Last reply", value: Self.describe(stats, draft: hasDraft))
                }
            }
        } header: {
            Text(part == .main ? "Chat model" : "Other chat models")
        } footer: {
            Text(part == .main ? "Only one model is loaded at a time." : "Models here aren't used; remove one to free space. Faster replies loads a small helper beside her model.")
        }
        .confirmationDialog("Remove Lexi to free space?", isPresented: $confirmRemoveSetup, titleVisibility: .visible) {
            Button("Remove Lexi", role: .destructive) { modelStore.removeSetupModel() }
        } message: {
            Text("She keeps running on \(Self.plainName(hosted.choice)). Lexi isn't used.")
        }
        .task {
            stats = await LLMEngine.shared.lastStats
            hasDraft = await LLMEngine.shared.hasDraft
        }
    }

    private func status(_ model: HostedModel?) -> String {
        guard let model else {
            switch modelStore.state {
            case .ready: return modelStore.installed == nil ? "Not on this phone" : "Ready"
            case .missing: return "Not installed"
            case .downloading(let f): return "Downloading \(Int(f * 100))%"
            case .checking: return "Checking"
            case .failed(let m): return m
            }
        }
        switch modelStore.hosted.state(model) {
        case .missing: return "Not downloaded"
        case .downloading(let f): return "Downloading \(Int(f * 100))%"
        case .checking: return "Checking"
        case .ready: return "Ready"
        case .failed: return "Download failed"
        }
    }

    /// The Wrens he can switch between from their rows.
    private static let wrens = [HostedCatalog.wren, HostedCatalog.wren2, HostedCatalog.wren22]

    /// Switches her to a downloaded hosted model; the chat model reloads on the next reply.
    private func switchTo(_ model: HostedModel) {
        guard let target = ChatModelChoice.allCases.first(where: { $0.hosted == model }) else { return }
        choice.wrappedValue = target
    }

    /// "Use" on a Wren row (Wren 1 and Wren 2 switch back and forth); other fallbacks only offer Remove.
    private func useAction(_ model: HostedModel) -> (() -> Void)? {
        guard Self.wrens.contains(model) else { return nil }
        return {
            switchTo(model)
            ModelGuideCenter.shared.open(.chat(model.id))
        }
    }

    private func fallbackRow(name: String, bytes: Int64, detail: String, use: (() -> Void)? = nil,
                             remove: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    Text(use == nil ? "Fallback, not in use" : "On this phone, not in use").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(size(bytes)).foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                if let use { Button("Use \(name)", action: use).buttonStyle(.borderless) }
                Button("Remove", role: .destructive, action: remove).buttonStyle(.borderless)
            }
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }
    }

    static func describe(_ s: ReplyStats, draft: Bool) -> String {
        var parts = [String(format: "first word %.1f s", s.firstTokenSeconds), String(format: "%.1f tokens/s", s.tokensPerSecond)]
        if s.usedDraft { parts.append("draft kept \(Int(s.acceptance * 100))%") } else if !draft { parts.append("no draft") }
        return parts.joined(separator: ", ")
    }

    private var choice: Binding<ChatModelChoice> {
        Binding(get: { modelStore.hosted.choice }, set: { value in
            guard value != modelStore.hosted.choice else { return }
            if let model = value.hosted, !HostedModelStore.isReady(model) {
                modelStore.hosted.download(model)
                return
            }
            modelStore.hosted.choice = value
            Task { await LLMEngine.shared.unload() }
        })
    }

    @ViewBuilder private func row(_ model: HostedModel, inUse: Bool, title: String? = nil) -> some View {
        let hosted = modelStore.hosted
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title ?? model.displayName)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: model.size, countStyle: .file)).foregroundStyle(.secondary)
            }
            switch hosted.state(model) {
            case .missing:
                if let detail = hosted.detail(model) { Text(detail).font(.caption).foregroundStyle(.secondary) }
                Button("Download") {
                    hosted.download(model)
                    // Step-by-step guide for a chat model (not the small speed helper).
                    if model != HostedCatalog.draft { ModelGuideCenter.shared.open(.chat(model.id)) }
                }.buttonStyle(.borderless)
            case .downloading(let fraction):
                ProgressView(value: fraction)
                Text("\(Int(fraction * 100))% · \(hosted.detail(model) ?? "Starting…")").font(.caption).foregroundStyle(.secondary)
                Button("Stop") { hosted.cancel(model) }.buttonStyle(.borderless)
            case .checking:
                Text("Checking").font(.caption).foregroundStyle(.secondary)
            case .ready:
                // The model she runs on keeps no Remove here once the fallback is gone, so she is
                // never left without a chat model.
                if hosted.canRemove(model) {
                    Button("Remove", role: .destructive) {
                        Task {
                            if hosted.choice.hosted == model || model == HostedCatalog.draft { await LLMEngine.shared.unload() }
                            hosted.remove(model)
                        }
                    }.buttonStyle(.borderless)
                }
            case .failed(let message):
                Text(message).font(.caption).foregroundStyle(.red)
                Button("Try again") {
                    hosted.download(model)
                    if model != HostedCatalog.draft { ModelGuideCenter.shared.open(.chat(model.id)) }
                }.buttonStyle(.borderless)
            }
            Text(model.source).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Portrait and landscape photos: his preference and the shape packs for the photo model in use.
struct PhotoShapeSection: View {
    @Environment(ModelStore.self) private var modelStore
    /// Her camera shows the picker on its main page; Advanced shows only the packs.
    var showsPicker = true

    var body: some View {
        let shapes = modelStore.shapes
        let kinds = Array(Set([modelStore.imageKind, Comics.Look.modelKind]))
            .filter { ModelStore.imageFilesPresent(ImageModelCatalog.spec($0)) }
            .sorted { $0.rawValue < $1.rawValue }
        Section {
            if showsPicker {
                Picker("Photo shape", selection: Binding(get: { shapes.preference }, set: { shapes.preference = $0 })) {
                    ForEach(ShapePackStore.Preference.allCases) { Text($0.label).tag($0) }
                }
            }
            ForEach(kinds, id: \.self) { kind in
                let spec = ImageModelCatalog.spec(kind)
                VStack(alignment: .leading, spacing: 4) {
                    Text(spec.displayName)
                    ForEach([ImageShape.portrait, .landscape], id: \.self) { shape in
                        let size = shape.size(xl: spec.isXL)
                        HStack {
                            Text("\(shape.rawValue.capitalized) \(size.width) x \(size.height)").font(.caption)
                            Spacer()
                            Text(status(kind, shape)).font(.caption).foregroundStyle(.secondary)
                        }
                        if ShapePackStore.isInstalled(kind, shape), shapes.health.state(kind, shape) == .stalled {
                            Button("Try \(shape.rawValue) again") { shapes.tryPackAgain(kind, shape) }
                                .buttonStyle(.borderless).font(.caption)
                        }
                        if case .working(_, let fraction) = shapes.state(kind, shape) { ProgressView(value: fraction) }
                    }
                    if ShapePackStore.needsUpdate(kind), !shapes.isWorking {
                        Button("Update the shapes to match this model") { shapes.install(kind) }.buttonStyle(.borderless)
                    }
                    if [ImageShape.portrait, .landscape].allSatisfy({ ShapePackStore.isInstalled(kind, $0) }) {
                        Button("Remove the shapes", role: .destructive) { shapes.remove(kind) }.buttonStyle(.borderless)
                    } else if !shapes.isWorking {
                        Button("Get portrait and landscape") { shapes.install(kind) }.buttonStyle(.borderless)
                    }
                }
            }
        } header: {
            Text("Photo shapes")
        } footer: {
            Text("Portrait and landscape packs for each photo model. Without them, photos stay square.")
        }
    }

    private func status(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) -> String {
        if ShapePackStore.isInstalled(kind, shape) {
            switch modelStore.shapes.health.state(kind, shape) {
            case .proven: return "Ready"
            case .untested: return "Ready, square until one finishes"
            case .stalled: return "Stalled finishing; using square"
            }
        }
        switch modelStore.shapes.state(kind, shape) {
        case .working(let phase, _): return phase
        case .failed(let message): return message
        default: return "Not installed"
        }
    }
}

/// Dates she keeps: anniversaries, birthdays, plans and things he mentioned for a day.
struct DatedMemorySection: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \DatedMemory.date) private var dated: [DatedMemory]
    @State private var text = ""
    @State private var date = Date()
    @State private var kind = DatedKind.plan

    var body: some View {
        Section {
            ForEach(dated) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text)
                    Text("\(item.kind.label), \(item.date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onDelete { offsets in
                for index in offsets { context.delete(dated[index]) }
                try? context.save()
            }
            TextField("Something with a date", text: $text)
            DatePicker("Date", selection: $date, displayedComponents: .date)
            Picker("Kind", selection: $kind) {
                ForEach(DatedKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Button("Add") {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                context.insert(DatedMemory(text: trimmed, date: date, kind: kind))
                try? context.save()
                text = ""
            }
        } header: {
            Text("Dates she remembers")
        } footer: {
            Text("She also notes days you mention (\"tomorrow\", \"Friday\", \"June 3\") and brings them up when they come round.")
        }
    }
}

/// One encrypted file with everything: chats, memories, persona, captions, comics, her photos, rooms
/// and references. Saved only where he picks in Files; restored from a file he picks.
struct BackupView: View {
    @Environment(\.modelContext) private var context
    @State private var passphrase = ""
    @State private var again = ""
    @State private var working: String?
    @State private var fraction = 0.0
    @State private var exported: URL?
    @State private var showMover = false
    @State private var showImporter = false
    @State private var restoreFile: URL?
    @State private var restorePassphrase = ""
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                SecureField("Passphrase", text: $passphrase)
                SecureField("Passphrase again", text: $again)
                Button("Make a backup") { makeBackup() }
                    .disabled(working != nil || passphrase.count < 8 || passphrase != again)
            } header: {
                Text("Back up")
            } footer: {
                Text("At least 8 characters. Encrypted on this phone with AES-256-GCM and a key made from your passphrase; without it the file can't be opened, and it can't be recovered. You choose where it's saved. Hope never puts it in iCloud on its own. Downloaded models aren't included.")
            }
            Section {
                Button("Restore from a file") { showImporter = true }.disabled(working != nil)
                if restoreFile != nil {
                    SecureField("Its passphrase", text: $restorePassphrase)
                    Button("Restore", role: .destructive) { restore() }.disabled(restorePassphrase.isEmpty || working != nil)
                }
            } header: {
                Text("Restore")
            } footer: {
                Text("Restoring replaces everything in Hope with the backup the next time Hope opens. The models on this phone stay.")
            }
            Section {
                NavigationLink("Her profile") { HerProfileView() }
            } footer: {
                Text("Import, save or undo her personal details only.")
            }
            if let working {
                Section { ProgressView(working, value: fraction) }
            }
            if let message {
                Section { Text(message) }
            }
        }
        .navigationTitle("Backup")
        .fileMover(isPresented: $showMover, file: exported) { result in
            switch result {
            case .success: message = "Backup saved."
            case .failure(let error): message = "Not saved: \(error.localizedDescription)"
            }
            if let exported { try? FileManager.default.removeItem(at: exported.deletingLastPathComponent()) }
            exported = nil
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [UTType(filenameExtension: HopeBackup.fileExtension) ?? .data, .data, .item]) { result in
            if case .success(let url) = result { restoreFile = url; restorePassphrase = "" }
        }
        .onDisappear { passphrase = ""; again = ""; restorePassphrase = "" }
    }

    private func makeBackup() {
        try? context.save()
        let secret = passphrase
        working = "Encrypting"
        fraction = 0
        message = nil
        Task {
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try HopeBackup.export(passphrase: secret) { f in Task { @MainActor in fraction = f } }
                }.value
                exported = url
                showMover = true
                passphrase = ""
                again = ""
            } catch {
                message = "The backup didn't finish: \(error.localizedDescription)"
            }
            working = nil
        }
    }

    private func restore() {
        guard let file = restoreFile else { return }
        let secret = restorePassphrase
        working = "Checking the backup"
        fraction = 0
        message = nil
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try HopeBackup.stageRestore(from: file, passphrase: secret) { f in Task { @MainActor in fraction = f } }
                }.value
                message = "Ready. Close Hope (swipe it away) and open it again to finish restoring."
                restoreFile = nil
                restorePassphrase = ""
            } catch let error as BackupArchive.BackupError where error == .wrongPassphrase {
                message = "That passphrase doesn't open this backup."
            } catch {
                message = "Couldn't restore: \(error.localizedDescription)"
            }
            working = nil
        }
    }
}

/// Names that must never come up anywhere in Hope. Typed and kept only on this phone; never in the
/// code. Any child at all is kept out of photos, comics, captions and GIFs regardless.
struct NeverMentionSection: View {
    @AppStorage("neverMentionNames") private var names = ""
    @AppStorage("familyNames") private var family = ""

    static func apply() {
        ChildrenGuard.privateNames = ChildrenGuard.names(from: UserDefaults.standard.string(forKey: "neverMentionNames") ?? "")
        ChildrenGuard.familyNames = ChildrenGuard.names(from: UserDefaults.standard.string(forKey: "familyNames") ?? "")
    }

    var body: some View {
        Section {
            TextField("Names, separated by commas", text: $names, axis: .vertical)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .onChange(of: names) { Self.apply() }
        } header: {
            Text("Never mention")
        } footer: {
            Text("Names here are blocked everywhere: she never brings them up, they are never remembered, and no photo, comic, caption or GIF with them is made. Don't list family she should talk about; put them under Family instead. Kept only on this phone.")
        }
        Section {
            TextField("Names, separated by commas", text: $family, axis: .vertical)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .onChange(of: family) { Self.apply() }
        } header: {
            Text("Family")
        } footer: {
            Text("She may talk about your family warmly in everyday chat and remember their birthdays. They never come up in intimate chat, and children are always kept out of photos, comics, captions and GIFs. Kept only on this phone.")
        }
    }
}

import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import HopeCore

/// Which chat model she runs on: the one from setup, or one of the two hosted 8B models from his
/// private release (downloaded only when he taps Download). Plus faster replies (the draft model).
struct ChatModelChoiceSection: View {
    @Environment(ModelStore.self) private var modelStore
    @State private var stats: ReplyStats?
    @State private var hasDraft = false

    var body: some View {
        let hosted = modelStore.hosted
        Section {
            // One chat model: the one she runs on now. The comparison picker was removed (2026-12-04).
            // Another model already downloaded is still listed, so it can be removed to free space.
            LabeledContent("She runs on", value: hosted.choice.label)
            ForEach([HostedCatalog.wren, HostedCatalog.lunaris, HostedCatalog.stheno]) { model in
                if hosted.choice.hosted == model || HostedModelStore.isReady(model) {
                    row(model)
                }
            }
            Toggle("Faster replies", isOn: Binding(get: { hosted.fasterReplies }, set: { value in
                hosted.fasterReplies = value
                if value { hosted.fetchDraftIfNeeded() }
            }))
            row(HostedCatalog.draft)
            if let stats {
                LabeledContent("Last reply", value: Self.describe(stats, draft: hasDraft))
            }
        } header: {
            Text("Chat model")
        } footer: {
            Text("Only one chat model is loaded at a time. Faster replies loads a small 1B draft model next to it when memory allows; replies read the same, just sooner.")
        }
        .task {
            stats = await LLMEngine.shared.lastStats
            hasDraft = await LLMEngine.shared.hasDraft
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

    @ViewBuilder private func row(_ model: HostedModel) -> some View {
        let hosted = modelStore.hosted
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(model.displayName)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: model.size, countStyle: .file)).foregroundStyle(.secondary)
            }
            switch hosted.state(model) {
            case .missing:
                if let detail = hosted.detail(model) { Text(detail).font(.caption).foregroundStyle(.secondary) }
                Button("Download") { hosted.download(model) }.buttonStyle(.borderless)
            case .downloading(let fraction):
                ProgressView(value: fraction)
                Text("\(Int(fraction * 100))% · \(hosted.detail(model) ?? "Starting…")").font(.caption).foregroundStyle(.secondary)
                Button("Stop") { hosted.cancel(model) }.buttonStyle(.borderless)
            case .checking:
                Text("Checking").font(.caption).foregroundStyle(.secondary)
            case .ready:
                Button("Remove", role: .destructive) {
                    Task {
                        if hosted.choice.hosted == model || model == HostedCatalog.draft { await LLMEngine.shared.unload() }
                        hosted.remove(model)
                    }
                }.buttonStyle(.borderless)
            case .failed(let message):
                Text(message).font(.caption).foregroundStyle(.red)
                Button("Try again") { hosted.download(model) }.buttonStyle(.borderless)
            }
            Text(model.source).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Portrait and landscape photos: his preference and the shape packs for the photo model in use.
struct PhotoShapeSection: View {
    @Environment(ModelStore.self) private var modelStore

    var body: some View {
        let shapes = modelStore.shapes
        let kinds = Array(Set([modelStore.imageKind, Comics.Look.modelKind]))
            .filter { ModelStore.imageFilesPresent(ImageModelCatalog.spec($0)) }
            .sorted { $0.rawValue < $1.rawValue }
        Section {
            Picker("Photo shape", selection: Binding(get: { shapes.preference }, set: { shapes.preference = $0 })) {
                ForEach(ShapePackStore.Preference.allCases) { Text($0.label).tag($0) }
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
            Text("Photo shape")
        } footer: {
            Text("Automatic picks portrait for full-length photos and landscape for wide scenes, and follows words like \"portrait\" or \"landscape\" in your request. Comic panels use the shape closest to their frame. Without the shapes, photos stay square. A new shape is used on its own only after one picture with it has finished (ask for portrait or landscape, or pick it above, to try it). A shape whose picture stalls while finishing goes back to square until you tap Try again.")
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

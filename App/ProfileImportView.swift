import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import HopeCore

/// Reads and writes her personal details (`HerDetails`) on the phone. An import touches only these:
/// the persona fields and core sheet on `Relationship`, her texting examples, and the "Never mention"
/// list. Chats, memories, photos, library, rooms, models and other settings are never read or written.
enum HerDetailsStore {
    static let undoKey = "profileImportUndo"
    static let neverMentionKey = "neverMentionNames"

    @MainActor
    static func current(in context: ModelContext) -> HerDetails {
        let relationship = Relationship.current(in: context)
        return HerDetails(
            profile: relationship.profile,
            coreSheet: relationship.coreSheet,
            voiceExamplesText: relationship.voiceExamplesText,
            neverMentionNames: UserDefaults.standard.string(forKey: neverMentionKey) ?? ""
        )
    }

    @MainActor
    static func write(_ details: HerDetails, in context: ModelContext) {
        let relationship = Relationship.current(in: context)
        relationship.profile = details.profile
        relationship.coreSheet = details.coreSheet
        relationship.voiceExamplesText = details.voiceExamplesText
        try? context.save()
        UserDefaults.standard.set(details.neverMentionNames, forKey: neverMentionKey)
        NeverMentionSection.apply()
    }

    /// Her details from just before the last import, kept so one tap puts them back.
    static var undo: HerDetails? {
        get { UserDefaults.standard.data(forKey: undoKey).flatMap { try? JSONDecoder().decode(HerDetails.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: undoKey)
            } else {
                UserDefaults.standard.removeObject(forKey: undoKey)
            }
        }
    }

    static let labels: [PersonaProfile.Field: String] = [
        .herName: "Her name",
        .relationship: "What she is to you",
        .appearance: "Her look",
        .personality: "Her personality",
        .howSheTalks: "How she talks",
        .sharedHistory: "Your shared history",
        .inJokes: "In-jokes",
        .hisLikes: "Your likes",
        .hisLimits: "Your limits",
        .explicitness: "How explicit she gets",
    ]
}

/// Settings > Backup: "Her profile". Import overwrites her personal details with the file's and leaves
/// everything else alone; Save writes her current details to a file he picks a place for.
struct HerProfileSection: View {
    @Environment(\.modelContext) private var context
    @Environment(ModelStore.self) private var modelStore
    @State private var importing = false
    @State private var pending: ProfileFile?
    @State private var plan: ProfileImport.Plan?
    @State private var switchPhotos = true
    @State private var exported: URL?
    @State private var showMover = false
    @State private var message: String?
    @State private var hasUndo = HerDetailsStore.undo != nil

    var body: some View {
        Section {
            Button("Import her profile") { importing = true }
            Button("Save her profile to a file") { save() }
            if hasUndo {
                Button("Undo the last profile import") { undo() }
            }
            if let message { Text(message).font(.footnote) }
        } header: {
            Text("Her profile")
        } footer: {
            Text("Importing overwrites only her personal details (name, background, personality, look words and the rest of her persona, plus her photo model if you choose). Chats, memories, photos, library, rooms and other settings stay as they are. Her old details are kept so you can undo.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .data, .item]) { result in
            if case .success(let url) = result { read(url) }
        }
        .fileMover(isPresented: $showMover, file: exported) { result in
            switch result {
            case .success: message = "Her profile was saved."
            case .failure(let error): message = "Not saved: \(error.localizedDescription)"
            }
            if let exported { try? FileManager.default.removeItem(at: exported.deletingLastPathComponent()) }
            exported = nil
        }
        .sheet(item: Binding(get: { plan.map(PlanBox.init) }, set: { if $0 == nil { plan = nil; pending = nil } })) { box in
            NavigationStack { preview(box.plan) }
        }
    }

    private struct PlanBox: Identifiable {
        let plan: ProfileImport.Plan
        var id: String { plan.lines.map { $0.id + "\($0.change)" }.joined() }
    }

    private var photoKind: ImageModelSpec.Kind? { ProfileImport.photoModelKind(pending?.photoModel) }

    @ViewBuilder
    private func preview(_ plan: ProfileImport.Plan) -> some View {
        Form {
            Section {
                ForEach(plan.lines) { line in
                    LabeledContent(line.label, value: Self.word(line.change))
                }
            } header: {
                Text("Her details")
            } footer: {
                Text("Only these details change. Nothing else in Hope is touched.")
            }
            if let model = pending?.photoModel {
                Section("Photo model") {
                    if let kind = photoKind {
                        if kind == modelStore.imageKind {
                            LabeledContent(ImageModelCatalog.spec(kind).displayName, value: "Already in use")
                        } else {
                            Toggle("Switch photos to \(ImageModelCatalog.spec(kind).displayName)", isOn: $switchPhotos)
                        }
                    } else {
                        Text("This build doesn't have the photo model this profile names (\(model.release ?? model.kind)) yet. Your photo model stays as it is.")
                            .font(.footnote)
                    }
                }
            }
        }
        .navigationTitle("Import her profile")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { self.plan = nil; pending = nil } }
            ToolbarItem(placement: .confirmationAction) { Button("Import") { apply(plan) } }
        }
    }

    private static func word(_ change: ProfileImport.Change) -> String {
        switch change {
        case .filled: "Filled in"
        case .replaced: "Overwritten"
        case .same: "Already the same"
        }
    }

    private func read(_ url: URL) {
        message = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let file = try ProfileFile.read(Data(contentsOf: url))
            pending = file
            switchPhotos = true
            plan = ProfileImport.plan(file, onto: HerDetailsStore.current(in: context), labels: HerDetailsStore.labels)
        } catch {
            message = error.localizedDescription
        }
    }

    private func apply(_ plan: ProfileImport.Plan) {
        HerDetailsStore.undo = HerDetailsStore.current(in: context)
        HerDetailsStore.write(plan.result, in: context)
        hasUndo = true
        var note = "Her profile was imported. \(plan.lines.filter { $0.change != .same }.count) details changed."
        if let kind = photoKind, kind != modelStore.imageKind, switchPhotos {
            Task {
                await ImageEngine.shared.unload()
                modelStore.useImageModel(kind)
                if kind == .character || kind == .privateModel {
                    ModelGuideCenter.shared.open(.photo(kind.rawValue))
                }
            }
            note += " Switching her photo model."
        }
        message = note
        self.plan = nil
        pending = nil
    }

    private func undo() {
        guard let old = HerDetailsStore.undo else { return }
        HerDetailsStore.write(old, in: context)
        HerDetailsStore.undo = nil
        hasUndo = false
        message = "Her details are back to how they were before the import. The photo model wasn't changed."
    }

    private func save() {
        message = nil
        let model = ProfileFile.PhotoModel(
            kind: modelStore.imageKind.rawValue,
            release: modelStore.imageKind == .character ? CharacterModel.tag : nil
        )
        let file = HerDetailsStore.current(in: context).profileFile(photoModel: model)
        do {
            let folder = FileManager.default.temporaryDirectory.appending(path: "profile-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = file.persona["herName"].map { "\($0)-profile.json" } ?? "her-profile.json"
            let url = folder.appending(path: name)
            try file.encoded().write(to: url, options: [.completeFileProtection])
            exported = url
            showMover = true
        } catch {
            message = "Not saved: \(error.localizedDescription)"
        }
    }
}

import Foundation
import Observation
import SwiftUI
import HopeCore

/// His story categories, favorites and last recipe, kept in one file inside Application
/// Support/Hope with complete file protection. Nothing ships pre-filled; he types every category.
@MainActor
@Observable
final class StoryCategoryStore {
    static let shared = StoryCategoryStore()

    private(set) var library = StoryCategoryLibrary()

    private var fileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Hope", directoryHint: .isDirectory)
            .appending(path: "StoryCategories.json")
    }

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(StoryCategoryLibrary.self, from: data) {
            library = saved
        }
    }

    var categories: [StoryCategory] { library.categories }
    var favorites: [StoryFavorite] { library.favorites }
    var last: StoryRecipe? { library.last }

    func category(_ id: UUID?) -> StoryCategory? { library.category(id) }

    func save(_ category: StoryCategory) {
        if let i = library.categories.firstIndex(where: { $0.id == category.id }) {
            library.categories[i] = category
        } else {
            library.categories.append(category)
        }
        persist()
    }

    func delete(_ category: StoryCategory) {
        library.categories.removeAll { $0.id == category.id }
        library.favorites.removeAll { $0.recipe.categoryID == category.id }
        if library.last?.categoryID == category.id { library.last = nil }
        persist()
    }

    func addFavorite(name: String, recipe: StoryRecipe) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        library.favorites.append(StoryFavorite(name: clean.isEmpty ? "Favorite" : clean, recipe: recipe))
        persist()
    }

    func deleteFavorite(_ favorite: StoryFavorite) {
        library.favorites.removeAll { $0.id == favorite.id }
        persist()
    }

    func remember(_ recipe: StoryRecipe) {
        library.last = recipe
        persist()
    }

    private func persist() {
        do {
            let folder = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(library)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        } catch {
            EngineLog.add("story categories not saved: \(error)")
        }
    }
}

/// The row of cards at the top of a new story: favorites, his categories, Surprise me and New.
struct StoryCategoryBar: View {
    let store: StoryCategoryStore
    let activeID: UUID?
    var onPick: (StoryCategory) -> Void
    var onFavorite: (StoryFavorite) -> Void
    var onSurprise: () -> Void
    var onNew: () -> Void
    var onEdit: (StoryCategory) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(store.favorites) { favorite in
                    card(title: favorite.name, symbol: "star.fill", active: false) { onFavorite(favorite) }
                        .contextMenu {
                            Button("Remove favorite", systemImage: "star.slash", role: .destructive) {
                                store.deleteFavorite(favorite)
                            }
                        }
                }
                ForEach(store.categories) { category in
                    card(title: category.displayName, symbol: "text.book.closed", active: category.id == activeID) {
                        onPick(category)
                    }
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { onEdit(category) }
                    }
                }
                if !store.categories.isEmpty {
                    card(title: "Surprise me", symbol: "dice", active: false, action: onSurprise)
                }
                card(title: store.categories.isEmpty ? "New category" : "New", symbol: "plus", active: false, action: onNew)
            }
            .padding(.vertical, 4)
        }
    }

    private func card(title: String, symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title3)
                Text(title)
                    .font(.footnote.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .frame(width: 96, height: 72)
            .background(active ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(active ? Color.accentColor : .clear, lineWidth: 1.5)
            }
        }
        .buttonStyle(.plain)
    }
}

/// Setting, end, beats and the must-have line for a story from a category. Drafted for him; he
/// only changes what he wants.
struct StoryRecipeSections: View {
    @Binding var recipe: StoryRecipe
    let category: StoryCategory
    @State private var newBeat = ""
    @State private var showMustHave = false

    var body: some View {
        Section("Setting") {
            choiceField("Setting", text: $recipe.setting, options: category.settings)
        }
        Section("Where it ends") {
            choiceField("Where it ends", text: $recipe.end, options: category.ends)
        }
        Section {
            ForEach(Array(recipe.beats.enumerated()), id: \.offset) { index, beat in
                Text(beat)
                    .swipeActions {
                        Button("Remove", role: .destructive) { removeBeat(at: index) }
                    }
            }
            .onMove { recipe.beats.move(fromOffsets: $0, toOffset: $1) }
            .onDelete { recipe.beats.remove(atOffsets: $0) }
            HStack {
                TextField("Add a beat", text: $newBeat)
                    .onSubmit(addTypedBeat)
                let unused = category.beats.filter { !recipe.beats.contains($0) }
                if !unused.isEmpty {
                    Menu {
                        ForEach(unused, id: \.self) { beat in
                            Button(beat) { recipe.beats.append(beat) }
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                    .accessibilityLabel("Add one of your beats")
                }
            }
        } header: {
            HStack {
                Text("Beats, in order")
                Spacer()
                EditButton().font(.caption)
            }
        } footer: {
            Text("Swipe to remove. Tap Edit to drag them into a new order.")
        }
        Section {
            if showMustHave || !recipe.mustHave.isEmpty {
                TextField("A line or detail it must include", text: $recipe.mustHave, axis: .vertical)
                    .lineLimit(1...4)
            } else {
                Button("Add a must-have line", systemImage: "plus") { showMustHave = true }
            }
        }
    }

    private func removeBeat(at index: Int) {
        guard recipe.beats.indices.contains(index) else { return }
        recipe.beats.remove(at: index)
    }

    private func addTypedBeat() {
        let clean = newBeat.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        recipe.beats.append(clean)
        newBeat = ""
    }

    private func choiceField(_ title: String, text: Binding<String>, options: [String]) -> some View {
        HStack {
            TextField(title, text: text, axis: .vertical)
                .lineLimit(1...3)
            if !options.isEmpty {
                Menu {
                    ForEach(options, id: \.self) { option in
                        Button(option) { text.wrappedValue = option }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                }
                .accessibilityLabel("Pick one of your options")
            }
        }
    }
}

/// Make or change a category. Each list field takes one item per line.
struct StoryCategoryEditor: View {
    @Environment(\.dismiss) private var dismiss
    let original: StoryCategory
    let isNew: Bool
    var onSave: (StoryCategory) -> Void
    var onDelete: (StoryCategory) -> Void

    @State private var name = ""
    @State private var role = ""
    @State private var seeds = ""
    @State private var arc = ""
    @State private var beats = ""
    @State private var settings = ""
    @State private var ends = ""
    @State private var voice = EroticLiterature.Voice.guided.rawValue
    @State private var tone = EroticLiterature.Tone.any.rawValue
    @State private var heat = EroticLiterature.Heat.any.rawValue
    @State private var minutes = 0
    @State private var choices = false
    @State private var confirmDelete = false
    @State private var problem: String?

    init(category: StoryCategory, isNew: Bool, onSave: @escaping (StoryCategory) -> Void,
         onDelete: @escaping (StoryCategory) -> Void) {
        original = category
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
        _name = State(initialValue: category.name)
        _role = State(initialValue: category.role)
        _seeds = State(initialValue: category.seeds.joined(separator: "\n"))
        _arc = State(initialValue: category.arc.joined(separator: "\n"))
        _beats = State(initialValue: category.beats.joined(separator: "\n"))
        _settings = State(initialValue: category.settings.joined(separator: "\n"))
        _ends = State(initialValue: category.ends.joined(separator: "\n"))
        _voice = State(initialValue: category.voice)
        _tone = State(initialValue: category.tone)
        _heat = State(initialValue: category.heat)
        _minutes = State(initialValue: category.minutes)
        _choices = State(initialValue: category.choices)
    }

    private var edited: StoryCategory {
        StoryCategory(id: original.id, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                      role: role.trimmingCharacters(in: .whitespacesAndNewlines),
                      seeds: StoryCategory.lines(seeds), arc: StoryCategory.lines(arc),
                      beats: StoryCategory.lines(beats), settings: StoryCategory.lines(settings),
                      ends: StoryCategory.lines(ends), voice: voice, tone: tone, heat: heat,
                      minutes: minutes, choices: choices)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                }
                Section {
                    TextField("Who she is in this mode, and how she talks", text: $role, axis: .vertical)
                        .lineLimit(3...10)
                } header: {
                    Text("Role and voice")
                }
                listSection("Mood words and phrases", text: $seeds)
                listSection("Arc, in order", text: $arc)
                listSection("Beats", text: $beats, footer: "These are drafted for you in this order. You can remove, reorder or add to them each time.")
                listSection("Settings to pick from", text: $settings, footer: "One is picked for you each time, a different one from last time when there's a choice.")
                listSection("Ends to pick from", text: $ends)
                Section {
                    Picker("Told in", selection: $voice) {
                        ForEach(EroticLiterature.Voice.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Picker("Tone", selection: $tone) {
                        ForEach(EroticLiterature.Tone.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Picker("Heat", selection: $heat) {
                        ForEach(EroticLiterature.Heat.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Picker("Length", selection: $minutes) {
                        Text("Usual").tag(0)
                        ForEach(EroticLiterature.ReadLength.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                    Toggle("Let me choose at key moments", isOn: $choices)
                } footer: {
                    Text("This setup doesn't count against your 300 words. Your hard rules always apply on top: everyone is a fictional adult, and nothing here can change that.")
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(.orange) }
                }
                if !isNew {
                    Section {
                        Button("Delete category", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "New category" : "Edit category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog("Delete this category?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    onDelete(original)
                    dismiss()
                }
            } message: {
                Text("Its favorites go with it. Stories already written stay.")
            }
        }
    }

    private func save() {
        let category = edited
        let all = ([category.name, category.role] + category.seeds + category.arc + category.beats
                   + category.settings + category.ends).joined(separator: "\n")
        if EroticLiterature.rejectsDraft(all) {
            problem = "This can't be saved: it mentions someone under 18, family, or a private name."
            return
        }
        onSave(category)
        dismiss()
    }

    private func listSection(_ title: String, text: Binding<String>, footer: String? = nil) -> some View {
        Section {
            TextField("One per line", text: text, axis: .vertical)
                .lineLimit(2...10)
        } header: {
            Text(title)
        } footer: {
            if let footer { Text(footer) }
        }
    }
}

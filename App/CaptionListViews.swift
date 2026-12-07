import SwiftUI
import UniformTypeIdentifiers
import HopeCore

/// His imported caption list (his request): kept in Application Support/Hope/CaptionList.json with
/// complete file protection (so it goes into his encrypted backup with the rest), never sent anywhere.
/// His text is kept as he wrote it; no screening at import (his rule).
@Observable
@MainActor
final class CaptionListStore {
    static let shared = CaptionListStore()

    private(set) var entries: [CaptionListEntry] = []
    private var loaded = false

    var ready: [CaptionListEntry] { entries.filter { !$0.isUsed } }
    var used: [CaptionListEntry] { entries.filter(\.isUsed).sorted { ($0.usedAt ?? .distantPast) > ($1.usedAt ?? .distantPast) } }

    private var fileURL: URL { Storage.directory.appending(path: "CaptionList.json") }

    func loadIfNeeded() {
        guard !loaded else { return }
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([CaptionListEntry].self, from: data) {
            entries = saved
            loaded = true
        } else if !FileManager.default.fileExists(atPath: fileURL.path) {
            // Nothing saved yet. (A file that exists but can't be read now, e.g. while locked, is
            // tried again next time rather than written over.)
            loaded = true
        }
    }

    /// Reads one picked file and adds it to (or replaces) his list. Returns a short note for the screen.
    func importFile(_ url: URL, replace: Bool) -> String {
        loadIfNeeded()
        guard loaded else { return "The list can't be opened right now. Unlock the phone and try again." }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return "That file couldn't be read." }
        let text = String(decoding: data, as: UTF8.self)
        let parsed = CaptionList.parse(text)
        guard !parsed.captions.isEmpty else { return "No captions found. Put one caption per line, below the lines that start with #." }
        let merged = CaptionList.merge(entries, adding: parsed.captions, replace: replace, now: .now)
        entries = merged.entries
        save()
        var parts = ["Added \(merged.added) caption\(merged.added == 1 ? "" : "s")."]
        if merged.alreadyThere > 0 { parts.append("\(merged.alreadyThere) already in your list.") }
        if parsed.repeats > 0 { parts.append("\(parsed.repeats) repeated in the file.") }
        if parsed.shortened > 0 { parts.append("\(parsed.shortened) cut to 120 characters.") }
        return parts.joined(separator: " ")
    }

    /// Called whenever a captioned photo is saved with these words.
    func markUsed(_ words: String) {
        loadIfNeeded()
        guard loaded, !words.isEmpty else { return }
        if CaptionList.markUsed(&entries, words: words, now: .now) { save() }
    }

    func putBack(_ id: UUID) { update(id) { $0.usedAt = nil } }
    func setUsed(_ id: UUID) { update(id) { $0.usedAt = .now } }
    func remove(_ id: UUID) { entries.removeAll { $0.id == id }; save() }
    func putAllBack() { for i in entries.indices { entries[i].usedAt = nil }; save() }
    func removeUsed() { entries.removeAll(where: \.isUsed); save() }
    func removeAll() { entries = []; save() }

    private func update(_ id: UUID, _ change: (inout CaptionListEntry) -> Void) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[i])
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        Storage.protect(fileURL)
    }
}

/// Opened from "Pick from my list" in the caption editor: tap a caption to put it on the photo.
/// It is marked used when the photo is saved with it, so it stays here until then.
struct CaptionListPicker: View {
    var onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var store = CaptionListStore.shared
    @State private var importing = false
    @State private var replaceOnImport = false
    @State private var askReplace = false
    @State private var confirmClear = false
    @State private var note: String?
    @State private var showUsed = false
    @State private var search = ""

    private var readyShown: [CaptionListEntry] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? store.ready : store.ready.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            if let note {
                Section { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
            if store.entries.isEmpty {
                Section {
                    ContentUnavailableView("No caption list yet", systemImage: "list.bullet.rectangle",
                                           description: Text("Import a .txt file with one caption per line."))
                    Button("Import a list", systemImage: "square.and.arrow.down") { startImport(replace: false) }
                }
            } else if store.ready.isEmpty {
                Section {
                    ContentUnavailableView("All used", systemImage: "checkmark.circle",
                                           description: Text("Every caption in your list has been used. Import a new list, or put some back."))
                    Button("Import a list", systemImage: "square.and.arrow.down") { askReplace = true }
                }
            } else {
                Section {
                    ForEach(readyShown) { entry in
                        Button {
                            onPick(entry.text)
                            dismiss()
                        } label: {
                            Text(entry.text).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Delete", systemImage: "trash", role: .destructive) { store.remove(entry.id) }
                            Button("Mark used", systemImage: "checkmark") { store.setUsed(entry.id) }.tint(.gray)
                        }
                    }
                } header: {
                    Text("\(store.ready.count) left of \(store.entries.count)")
                } footer: {
                    Text("Tap one to put it on the photo. It's marked used once the photo is saved with it.")
                }
            }
            if !store.used.isEmpty {
                Section {
                    DisclosureGroup("Used (\(store.used.count))", isExpanded: $showUsed) {
                        ForEach(store.used) { entry in
                            Text(entry.text).foregroundStyle(.secondary)
                                .swipeActions(edge: .trailing) {
                                    Button("Put back", systemImage: "arrow.uturn.backward") { store.putBack(entry.id) }.tint(.blue)
                                    Button("Delete", systemImage: "trash", role: .destructive) { store.remove(entry.id) }
                                }
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Search your captions")
        .navigationTitle("My captions")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.loadIfNeeded() }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Import a list", systemImage: "square.and.arrow.down") {
                        if store.entries.isEmpty { startImport(replace: false) } else { askReplace = true }
                    }
                    if !store.used.isEmpty {
                        Button("Put all back", systemImage: "arrow.uturn.backward") { store.putAllBack() }
                        Button("Remove used", systemImage: "checkmark.circle.badge.xmark") { store.removeUsed() }
                    }
                    if !store.entries.isEmpty {
                        Button("Clear the list", systemImage: "trash", role: .destructive) { confirmClear = true }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Caption list options")
            }
        }
        .confirmationDialog("Import a list", isPresented: $askReplace, titleVisibility: .visible) {
            Button("Add to my list") { startImport(replace: false) }
            Button("Replace my list", role: .destructive) { startImport(replace: true) }
        } message: {
            Text("Add keeps what you have and skips captions already in it. Replace starts over with the new file.")
        }
        .confirmationDialog("Clear the whole caption list?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { store.removeAll(); note = nil }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text, .item]) { result in
            guard case .success(let url) = result else { return }
            note = store.importFile(url, replace: replaceOnImport)
        }
    }

    private func startImport(replace: Bool) {
        replaceOnImport = replace
        // Let the confirmation dialog finish closing before the Files sheet opens.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            importing = true
        }
    }
}

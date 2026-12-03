import SwiftUI
import HopeCore

/// Sizes for every place Hope's data can live. Measuring runs off the main thread and deletes nothing.
/// Clear caches removes only Library/Caches and temporary files, and only after a confirmation.
/// The duplicate-cache switch removes older specialized copies and leftover download temp files.
struct StorageView: View {
    private enum Phase {
        case idle, measuring, clearing
    }

    @State private var report: StorageReport?
    @State private var phase = Phase.measuring
    @State private var measureID = UUID()
    @State private var confirmClear = false
    @State private var clearFailures: [CacheClearFailure] = []
    @AppStorage(DuplicateCacheCleanup.key) private var removeDuplicates = true

    var body: some View {
        Form {
            Section {
                Toggle("Remove duplicate model caches", isOn: $removeDuplicates)
            } footer: {
                Text("On, Hope keeps the newest specialized copy of a model and removes older copies of that same size, and removes download files left in temporary storage. Off, those stay until you tap Clear caches. Installed models are not touched.")
            }
            if report != nil {
                Section {
                    Button("Clear caches", role: .destructive) { confirmClear = true }
                        .disabled(phase != .idle || clearableBytes == 0)
                } footer: {
                    Text("Deletes the contents of Library/Caches and temporary files (\(Self.format(clearableBytes))). Leaves Application Support, including models, images, clips and the conversation store, plus Documents, the share inbox and restore folders.")
                }
            }
            if !clearFailures.isEmpty {
                Section {
                    ForEach(clearFailures) { failure in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(failure.path)
                            Text(failure.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Still there")
                } footer: {
                    Text("These could not be deleted. Something may be using them.")
                }
            }
            if let report {
                Section {
                    LabeledContent("Total", value: Self.format(report.total))
                        .font(.headline)
                } footer: {
                    Text("The total is the rows at the left edge. Rows under another are already included in the row above them. Sizes are the space the files take on disk. iOS Settings can also count copies this screen cannot open. Clear caches deletes the contents of Library/Caches and temporary files, and only after you confirm.")
                }
                Section {
                    ForEach(report.lines) { line in
                        StorageRows(line: line, depth: 0)
                    }
                }
            }
            if phase != .idle {
                Section {
                    ProgressView(statusText)
                }
            }
        }
        .navigationTitle("Storage")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Measure again") { Task { await measure() } }
                    .disabled(phase != .idle)
            }
        }
        .confirmationDialog("Clear caches?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear caches", role: .destructive) { Task { await clearCaches() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes \(Self.format(clearableBytes)) from Library/Caches and temporary files. Application Support (models, images, clips and the conversation store), Documents, the share inbox and restore folders stay.")
        }
        .task { await measure() }
        .onChange(of: removeDuplicates) { _, on in
            guard on else { return }
            Task { await pruneThenMeasure() }
        }
    }

    private func pruneThenMeasure() async {
        let caches = URL.cachesDirectory
        let temporary = FileManager.default.temporaryDirectory
        await Task.detached(priority: .utility) {
            guard DuplicateCacheCleanup.enabled, !ImageEngine.shared.activity.isBusy else { return }
            _ = CacheHygiene.prune(caches: caches, temporary: temporary)
        }.value
        await measure()
    }

    private var clearableBytes: Int64 {
        guard let report else { return 0 }
        func bytes(_ id: String) -> Int64 { report.lines.first { $0.id == id }?.bytes ?? 0 }
        return bytes("caches") + bytes("tmp")
    }

    private var statusText: String {
        if phase == .clearing { return "Clearing caches…" }
        return report == nil ? "Measuring…" : "Measuring again…"
    }

    private func measure() async {
        guard phase != .clearing else { return }
        let id = UUID()
        measureID = id
        phase = .measuring
        let roots = Self.phoneRoots()
        let measured = await Task.detached(priority: .utility) {
            StorageSurvey.measure(roots)
        }.value
        guard measureID == id, !Task.isCancelled else { return }
        report = measured
        phase = .idle
    }

    private func clearCaches() async {
        guard phase == .idle else { return }
        let id = UUID()
        measureID = id
        phase = .clearing
        clearFailures = []
        let roots = Self.phoneRoots()
        let cleared = await Task.detached(priority: .utility) {
            StorageSurvey.clearCaches(roots)
        }.value
        guard measureID == id, !Task.isCancelled else { return }
        clearFailures = cleared.failures
        phase = .measuring
        let measured = await Task.detached(priority: .utility) {
            StorageSurvey.measure(roots)
        }.value
        guard measureID == id, !Task.isCancelled else { return }
        report = measured
        phase = .idle
    }

    /// The real folders on this phone. Does not create any of them.
    private static func phoneRoots() -> StorageRoots {
        let documents = URL.documentsDirectory
        return StorageRoots(
            container: documents.deletingLastPathComponent(),
            applicationSupport: .applicationSupportDirectory,
            documents: documents,
            caches: .cachesDirectory,
            temporary: FileManager.default.temporaryDirectory,
            appGroup: FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ShareInbox.appGroup)
        )
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct StorageRows: View {
    let line: StorageLine
    let depth: Int

    var body: some View {
        LabeledContent {
            Text(StorageView.format(line.bytes))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(line.title)
                    .fontWeight(depth == 0 ? .semibold : .regular)
                if let note = line.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.leading, CGFloat(depth) * 12)
        ForEach(line.children) { child in
            StorageRows(line: child, depth: depth + 1)
        }
    }
}

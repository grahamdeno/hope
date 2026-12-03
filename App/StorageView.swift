import SwiftUI
import HopeCore

/// Read-only sizes for every place Hope's data can live. Measuring runs off the main thread.
struct StorageView: View {
    @State private var report: StorageReport?
    @State private var measuring = true
    @State private var measureID = UUID()

    var body: some View {
        Form {
            if let report {
                Section {
                    LabeledContent("Total", value: Self.format(report.total))
                        .font(.headline)
                } footer: {
                    Text("The total is the rows at the left edge. Rows under another are already included in the row above them. Sizes are the space the files take on disk. iOS Settings can also count copies this screen cannot open. Nothing here is deleted.")
                }
                Section {
                    ForEach(report.lines) { line in
                        StorageRows(line: line, depth: 0)
                    }
                }
            }
            if measuring {
                Section {
                    ProgressView(report == nil ? "Measuring…" : "Measuring again…")
                }
            }
        }
        .navigationTitle("Storage")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Measure again") { Task { await measure() } }
                    .disabled(measuring)
            }
        }
        .task { await measure() }
    }

    private func measure() async {
        let id = UUID()
        measureID = id
        measuring = true
        let roots = Self.phoneRoots()
        let measured = await Task.detached(priority: .utility) {
            StorageSurvey.measure(roots)
        }.value
        guard measureID == id, !Task.isCancelled else { return }
        report = measured
        measuring = false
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
